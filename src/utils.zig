//! Compile-time type queries and diagnostics. No runtime state.
const std = @import("std");
const core = @import("pipe.zig");
const di = @import("di.zig");
const End = core.End;

pub fn decl(T: type, comptime name: []const u8) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, name);
}

pub fn isTuple(T: type) bool {
    return @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple;
}

pub fn fields(T: type) []const type {
    return @typeInfo(T).@"struct".field_types;
}

pub fn Target(P: type, S: type, Env: type) type {
    if (!isSource(S))
        @compileError("run expects a source first, such as fromSlice(items), found " ++ @typeName(S));
    di.check(Env);
    const T = Instance(P, S.Item);
    const Out = output(T, S.Item);
    if (Out != End)
        @compileError("run needs a pipe that ends in a sink, and this one emits " ++ @typeName(Out) ++ ": end it with forEach(handler) or drain()");
    return T;
}

pub fn isSource(S: type) bool {
    return decl(S, "Item") and decl(S, "run");
}

/// Normalize callback literals at compile time so a step has the same type
/// wherever it's constructed. Only push and finish run on the stream.
pub fn Callbacks(comptime f: anytype) type {
    const F = @TypeOf(f);
    if (@hasField(F, "start")) @compileError("step has no start hook: set up state in init");
    const emit = f.push;
    const end = if (@hasField(F, "finish")) f.finish else {};
    const state = if (@hasField(F, "bind")) f.bind else {};
    const out = if (@hasField(F, "output")) f.output else null;
    return struct {
        pub const push = emit;
        pub fn finish(s: anytype, down: anytype) !void {
            if (@TypeOf(end) != void) try end(s, down);
        }
        pub const State = state;
        pub const Output: ?fn (type) type = out;
    };
}

pub fn needsInit(P: type) bool {
    return @TypeOf(P.Operator.State) != void;
}

pub fn Instance(Op: type, In: type) type {
    const P = if (isTuple(Op)) @TypeOf(core.pipe(@as(Op, undefined))) else Op;
    if (!decl(P, "Operator")) @compileError("expected a pipe or a tuple of pipes, found " ++ @typeName(Op));
    if (!needsInit(P)) return P;
    return core.Pipe(P.Operator.State(In, @FieldType(P, "state")), P.Operator, @as(P, undefined).metadata);
}

pub fn output(P: type, In: type) type {
    if (@hasDecl(P.Operator, "Output")) {
        if (P.Operator.Output) |result| return result(In);
    }
    const S = @FieldType(P, "state");
    return if (decl(S, "Output")) S.Output else In;
}

pub fn chain(In: type, Ops: type) struct { Tuple: type, Output: type } {
    if (!isTuple(Ops) or fields(Ops).len == 0) @compileError("pipe expects a tuple of at least one pipe, found " ++ @typeName(Ops));
    var children: [fields(Ops).len]type = undefined;
    var T = In;
    for (fields(Ops), 0..) |Op, i| {
        if (T == End) {
            const name = @as(children[i - 1], undefined).metadata.get("name");
            const label = if (@TypeOf(name) == []const u8) name else "this pipe";
            @compileError("nothing can follow " ++ label ++ ": it is a sink");
        }
        children[i] = Instance(Op, T);
        T = output(children[i], T);
    }
    return .{ .Tuple = @Tuple(&children), .Output = T };
}

pub fn stepOutput(comptime action: anytype, In: type, Out: type) type {
    const name = @tagName(action);
    const found = ", found one that returns " ++ @typeName(Out);
    switch (action) {
        .map => if (Out == void) @compileError("map expects a handler that returns a value: use tap or forEach for an effect"),
        .filter, .takeWhile => if (Out != bool) @compileError(name ++ " expects a predicate that returns bool" ++ found),
        .tap, .forEach, .drain => if (Out != void) @compileError(name ++ " expects a handler that returns nothing" ++ found ++ ": use map to emit it"),
    }
    return switch (action) {
        .map => Out,
        .forEach, .drain => End,
        else => In,
    };
}

pub fn element(In: type) type {
    switch (@typeInfo(In)) {
        .pointer => |p| if (p.size == .slice or (p.size == .one and @typeInfo(p.child) == .array)) return std.meta.Elem(In),
        .array => return std.meta.Elem(In),
        else => {},
    }
    @compileError("flatten expects slices or arrays, found " ++ @typeName(In));
}

pub fn Accumulator(comptime name: []const u8, Seed: type, comptime f: anytype) type {
    if (@typeInfo(@TypeOf(f)) != .@"fn") @compileError(name ++ " expects a reducer function, found " ++ @typeName(@TypeOf(f)));
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len < 2) @compileError(name ++ " expects a reducer that takes the state and an item");
    const A = params[params.len - 2] orelse Seed;
    if (A == comptime_int or A == comptime_float)
        @compileError(name ++ " cannot tell the type of its state: write the seed as @as(T, seed)");
    return A;
}

pub fn paths(In: type, Cases: type, comptime route: bool) struct { Tuple: type, Tests: type, Output: type } {
    const name = if (route) "route" else "branch";
    if (!isTuple(Cases) or fields(Cases).len == 0)
        @compileError(name ++ " expects a tuple of at least one " ++ (if (route) "case" else "pipe") ++ ", found " ++ @typeName(Cases));
    const cases = fields(Cases);
    var children: [cases.len]type = undefined;
    var checks: [cases.len]type = undefined;
    var Out: type = End;
    for (cases, 0..) |C, i| {
        const is_case = decl(C, "predicate");
        if (route and !is_case) @compileError("route expects cases: wrap each pipe in when(predicate, pipe) or otherwise(pipe)");
        if (!route and is_case) @compileError("branch gives every path each item: use route for when and otherwise");
        const always = !route or C.always;
        if (route and always and i + 1 < cases.len) @compileError("otherwise takes every item, so no case after it is reached: put it last");
        checks[i] = if (always) void else di.Bound(C.predicate, &.{In});
        if (!always and checks[i].Output != bool)
            @compileError("when expects a predicate that returns bool, found one that returns " ++ @typeName(checks[i].Output));
        const P = if (route) @FieldType(C, "pipe") else C;
        children[i] = Instance(P, In);
        const T = output(children[i], In);
        if (T == End) continue;
        if (Out != End and Out != T)
            @compileError(name ++ " expects its paths to emit one type, found " ++ @typeName(Out) ++ " and " ++ @typeName(T));
        Out = T;
    }
    return .{ .Tuple = @Tuple(&children), .Tests = @Tuple(&checks), .Output = Out };
}

/// Only composite states own tasks. Plain user data is never inspected.
pub fn threaded(T: type) bool {
    if (isTuple(T)) {
        for (fields(T)) |P| if (threaded(P)) return true;
        return false;
    }
    if (isSource(T)) return decl(T, "threaded") and T.threaded;
    const S = @FieldType(T, "state");
    return needsInit(T) and decl(S, "initInPlace") and S.threaded;
}

/// Zig infers the error set for a whole group by type-checking the same
/// launches as direct calls. No task list is built or retained.
pub fn TaskErrors(comptime launch: anytype, Args: type) type {
    const Direct = struct {
        aborted: std.Io.Event,
        pub fn spawn(_: *@This(), comptime f: anytype, args: anytype) @TypeOf(@call(.auto, f, args)) {
            unreachable;
        }
    };
    const Result = @TypeOf(@call(.auto, launch, .{@as(*Direct, undefined)} ++ @as(Args, undefined)));
    return @typeInfo(Result).error_union.error_set;
}
