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

pub fn Target(comptime P: core.Pipe, S: type, Env: type) type {
    if (!isSource(S))
        @compileError("run expects a source first, such as fromSlice(items), found " ++ @typeName(S));
    if (!isTuple(Env)) @compileError("run expects a tuple of dependencies, found " ++ @typeName(Env));
    const T = Instance(P, S.Item);
    const Out = output(T, S.Item);
    if (Out != End)
        @compileError("run needs a pipe that ends in a sink, and this one emits " ++ @typeName(Out) ++ ": end it with forEach(handler) or drain()");
    return T;
}

pub fn isSource(S: type) bool {
    return decl(S, "Item") and decl(S, "run");
}

/// Read the step signature without running the step or resolving any values.
pub fn stepOutput(comptime f: anytype, State: type, In: type) type {
    const Ctx = struct {
        pub const call = di.call;
        pub fn get(_: @This(), T: type) T {
            unreachable;
        }
    };
    const R = @TypeOf(f(@as(*State, undefined), @as(In, undefined), @as(Ctx, undefined)));
    return R.Output;
}

pub fn Instance(comptime op: anytype, In: type) type {
    const p = if (isTuple(@TypeOf(op))) core.pipe(op) else op;
    if (@TypeOf(p) != core.Pipe)
        @compileError("expected a pipe or a tuple of pipes, found " ++ @typeName(@TypeOf(op)));
    const S = p.implementation;
    const State = if (decl(S, "For")) S.For(In) else S;
    if (!decl(State, "push")) @compileError("a custom pipe needs push(self, item, ctx)");
    return State;
}

pub fn output(S: type, In: type) type {
    if (!@hasDecl(S, "Output")) return In;
    return if (@TypeOf(S.Output) == type) S.Output else S.Output(In);
}

const Layout = struct { Tuple: type, Output: type, threaded: bool };

pub fn chain(In: type, comptime ops: anytype) Layout {
    if (!isTuple(@TypeOf(ops)) or ops.len == 0) @compileError("pipe expects a tuple of at least one pipe, found " ++ @typeName(@TypeOf(ops)));
    var children: [ops.len]type = undefined;
    var has_tasks = false;
    var T = In;
    for (ops, 0..) |op, i| {
        children[i] = Instance(op, T);
        has_tasks = has_tasks or threaded(children[i]);
        T = output(children[i], T);
        if (T == End and i + 1 < ops.len) {
            const name = if (@TypeOf(op) == core.Pipe) op.metadata.get("name") else null;
            const label: []const u8 = if (@typeInfo(@TypeOf(name)) == .pointer) name else "this pipe";
            @compileError("nothing can follow " ++ label ++ ": it is a sink");
        }
    }
    return .{ .Tuple = @Tuple(&children), .Output = T, .threaded = has_tasks };
}

pub fn mapOutput(comptime f: anytype, In: type) type {
    const T = di.Output(f, &.{In});
    if (T == void) @compileError("map expects a handler that returns a value: use tap or forEach for an effect");
    return T;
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

pub fn paths(comptime mode: anytype, In: type, comptime ops: anytype) Layout {
    const route = mode == .route;
    const name = @tagName(mode);
    if (!isTuple(@TypeOf(ops)) or ops.len == 0)
        @compileError(name ++ " expects a tuple of at least one " ++ (if (route) "case" else "pipe") ++ ", found " ++ @typeName(@TypeOf(ops)));
    var children: [ops.len]type = undefined;
    var has_tasks = false;
    var Out: type = End;
    for (ops, 0..) |op, i| {
        const is_case = @typeInfo(@TypeOf(op)) == .@"struct" and @hasField(@TypeOf(op), "predicate");
        if (route) {
            if (!is_case) @compileError("route expects cases: wrap each pipe in when(predicate, pipe) or otherwise(pipe)");
            const fallback = @TypeOf(op.predicate) == @TypeOf(null);
            if (fallback and i + 1 < ops.len) @compileError("otherwise takes every item, so no case after it is reached: put it last");
            if (!fallback) assertPredicate("when", di.Output(op.predicate, &.{In}));
        } else if (is_case) @compileError("branch gives every path each item: use route for when and otherwise");
        children[i] = Instance(if (route) op.pipe else op, In);
        has_tasks = has_tasks or threaded(children[i]);
        const T = output(children[i], In);
        if (T == End) continue;
        if (Out != End and Out != T)
            @compileError(name ++ " expects its paths to emit one type, found " ++ @typeName(Out) ++ " and " ++ @typeName(T));
        Out = T;
    }
    return .{ .Tuple = @Tuple(&children), .Output = Out, .threaded = has_tasks };
}

pub fn threaded(T: type) bool {
    return @hasDecl(T, "threaded") and T.threaded;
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
