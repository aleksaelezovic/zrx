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

pub fn checkRun(S: type, Env: type) void {
    if (!isSource(S))
        @compileError("run expects a source first, such as fromSlice(items), found " ++ @typeName(S));
    di.check(Env);
}

pub fn isSource(S: type) bool {
    return decl(S, "Item") and decl(S, "run");
}

pub fn checkSink(T: type) void {
    if (T != End)
        @compileError("run needs a pipe that ends in a sink, and this one emits " ++ @typeName(T) ++ ": end it with forEach(handler) or drain()");
}

pub fn AsPipe(T: type) type {
    if (isTuple(T)) return @TypeOf(core.pipe(@as(T, undefined)));
    if (decl(T, "Bound")) return T;
    @compileError("expected a pipe or a tuple of pipes, found " ++ @typeName(T));
}

pub fn chain(In: type, Ops: type) struct { Tuple: type, inputs: []const type, Output: type } {
    if (!isTuple(Ops) or fields(Ops).len == 0) @compileError("pipe expects a tuple of at least one pipe, found " ++ @typeName(Ops));
    var children: [fields(Ops).len]type = undefined;
    var inputs: [fields(Ops).len]type = undefined;
    var T = In;
    for (fields(Ops), 0..) |Op, i| {
        if (T == End) {
            const name = @as(children[i - 1], undefined).metadata.get("name");
            const label = if (@TypeOf(name) == []const u8) name else "this pipe";
            @compileError("nothing can follow " ++ label ++ ": it is a sink");
        }
        inputs[i] = T;
        children[i] = AsPipe(Op).Bound(T);
        T = children[i].Output(T);
    }
    const bound_inputs = inputs;
    return .{ .Tuple = @Tuple(&children), .inputs = &bound_inputs, .Output = T };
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
    var output: type = End;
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
        children[i] = AsPipe(P).Bound(In);
        const T = children[i].Output(In);
        if (T == End) continue;
        if (output != End and output != T)
            @compileError(name ++ " expects its paths to emit one type, found " ++ @typeName(output) ++ " and " ++ @typeName(T));
        output = T;
    }
    return .{ .Tuple = @Tuple(&children), .Tests = @Tuple(&checks), .Output = output };
}

/// A source or a tuple of bound pipes can have a producer on another task.
pub fn threaded(T: type) bool {
    if (!isTuple(T)) return decl(T, "threaded") and T.threaded;
    for (fields(T)) |P| if (P.threaded) return true;
    return false;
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
