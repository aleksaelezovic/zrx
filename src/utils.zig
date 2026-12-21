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
    di.assertDependencies(Env);
    const T = Instance(P, S.Item);
    const Out = output(T, S.Item);
    if (Out != End)
        @compileError("run needs a pipe that ends in a sink, and this one emits " ++ @typeName(Out) ++ ": end it with forEach(handler) or drain()");
    return T;
}

pub fn isSource(S: type) bool {
    return decl(S, "Item") and decl(S, "run");
}

/// Only specialize a state when its storage or handler depends on In.
pub fn Instance(Op: type, In: type) type {
    const P = if (isTuple(Op)) @TypeOf(core.pipe(@as(Op, undefined))) else Op;
    if (!decl(P, "step") or !@hasField(P, "state"))
        @compileError("expected a pipe or a tuple of pipes, found " ++ @typeName(Op));
    const S = @FieldType(P, "state");
    const State = if (@hasDecl(S, "For")) S.For(In) else S;
    if (!decl(State, "push")) @compileError("a pipe state needs pub fn push(self, item, down), missing on " ++ @typeName(State));
    return core.WithMetadata(State, @as(P, undefined).metadata);
}

pub fn output(P: type, In: type) type {
    const S = @FieldType(P, "state");
    if (!@hasDecl(S, "Output")) return In;
    return if (@TypeOf(S.Output) == type) S.Output else S.Output(In);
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

pub fn assertMap(T: type) void {
    if (T == void) @compileError("map expects a handler that returns a value: use tap or forEach for an effect");
}

pub fn assertPredicate(comptime name: []const u8, T: type) void {
    if (T != bool) @compileError(name ++ " expects a predicate that returns bool, found one that returns " ++ @typeName(T));
}

pub fn assertEffect(comptime name: []const u8, T: type) void {
    if (T != void) @compileError(name ++ " expects a handler that returns nothing, found one that returns " ++ @typeName(T) ++ ": use map to emit it");
}

pub fn assertReducer(comptime name: []const u8, A: type, T: type) void {
    if (A != T) @compileError(name ++ " expects a reducer that returns its state, a " ++ @typeName(A) ++ ", found one that returns " ++ @typeName(T));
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

pub fn paths(comptime name: []const u8, In: type, Ops: type) struct { Tuple: type, Output: type } {
    if (!isTuple(Ops) or fields(Ops).len == 0)
        @compileError("branch expects a tuple of at least one pipe, found " ++ @typeName(Ops));
    var children: [fields(Ops).len]type = undefined;
    var Out: type = End;
    for (fields(Ops), 0..) |P, i| {
        if (decl(P, "predicate")) @compileError("branch gives every path each item: use route for when and otherwise");
        children[i] = Instance(P, In);
        const T = output(children[i], In);
        if (T == End) continue;
        if (Out != End and Out != T)
            @compileError(name ++ " expects its paths to emit one type, found " ++ @typeName(Out) ++ " and " ++ @typeName(T));
        Out = T;
    }
    return .{ .Tuple = @Tuple(&children), .Output = Out };
}

pub fn route(In: type, Cases: type) struct { Tuple: type, Tests: type, Output: type } {
    if (!isTuple(Cases) or fields(Cases).len == 0)
        @compileError("route expects a tuple of at least one case, found " ++ @typeName(Cases));
    const cases = fields(Cases);
    var pipes: [cases.len]type = undefined;
    var predicates: [cases.len]type = undefined;
    for (cases, 0..) |C, i| {
        if (!decl(C, "predicate")) @compileError("route expects cases: wrap each pipe in when(predicate, pipe) or otherwise(pipe)");
        if (C.always and i + 1 < cases.len) @compileError("otherwise takes every item, so no case after it is reached: put it last");
        predicates[i] = if (C.always) void else di.Bound(C.predicate, &.{In});
        if (!C.always) assertPredicate("when", predicates[i].Output);
        pipes[i] = @FieldType(C, "pipe");
    }
    const arms = paths("route", In, @Tuple(&pipes));
    return .{ .Tuple = arms.Tuple, .Tests = @Tuple(&predicates), .Output = arms.Output };
}

/// Only composite states own tasks. Plain user data is never inspected.
pub fn threaded(T: type) bool {
    if (isTuple(T)) {
        for (fields(T)) |P| if (threaded(P)) return true;
        return false;
    }
    if (isSource(T)) return decl(T, "threaded") and T.threaded;
    const S = @FieldType(T, "state");
    return decl(S, "initInPlace") and decl(S, "threaded") and S.threaded;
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
