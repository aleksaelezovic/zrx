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

pub const fields = std.meta.fieldTypes;

pub fn Target(comptime P: core.Pipe, S: type, Env: type) type {
    if (!isSource(S))
        @compileError("run expects a source first, such as fromSlice(items), found " ++ @typeName(S));
    if (!isTuple(Env)) @compileError("run expects a tuple of dependencies, found " ++ @typeName(Env));
    const T = Implementation(P, S.Item);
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

pub fn Implementation(comptime op: anytype, In: type) type {
    const p = if (isTuple(@TypeOf(op))) core.pipe(op) else op;
    if (@TypeOf(p) != core.Pipe)
        @compileError("expected a pipe or a tuple of pipes, found " ++ @typeName(@TypeOf(op)));
    const Def = p.implementation;
    const Impl = if (decl(Def, "For")) Def.For(In) else Def;
    if (!decl(Impl, "push")) @compileError("a custom pipe needs push(&state, item, ctx)");
    return Impl;
}

pub fn output(S: type, In: type) type {
    if (!@hasDecl(S, "Output")) return In;
    return if (@TypeOf(S.Output) == type) S.Output else S.Output(In);
}

pub fn initial(Impl: type) if (@hasDecl(Impl, "state")) @TypeOf(Impl.state) else void {
    return if (@hasDecl(Impl, "state")) Impl.state else {};
}

// The function declarations stay here. Only the corresponding states go
// in the tuple that push receives.
fn Layout(comptime impls: anytype, Out: type) type {
    var slots: [impls.len]type = undefined;
    var tasks = false;
    for (impls, 0..) |Impl, i| {
        slots[i] = @TypeOf(initial(Impl));
        tasks = tasks or threaded(Impl);
    }
    var inputs: @Tuple(&slots) = undefined;
    for (impls, 0..) |Impl, i| inputs[i] = initial(Impl);
    const values = inputs;
    const has_tasks = tasks;
    return struct {
        pub const children = impls;
        pub const State = di.Values(@TypeOf(values));
        pub const Output = Out;
        pub const threaded = has_tasks;

        pub fn acquire(s: *State, ctx: anytype) !void {
            try di.acquireAll(values, s, ctx, null);
        }

        pub fn release(s: *State, ctx: anytype) void {
            di.releaseAll(values, s, ctx, null);
        }
    };
}

pub fn chain(In: type, comptime ops: anytype) type {
    if (!isTuple(@TypeOf(ops)) or ops.len == 0) @compileError("pipe expects a tuple of at least one pipe, found " ++ @typeName(@TypeOf(ops)));
    var children: [ops.len]type = undefined;
    var T = In;
    for (ops, 0..) |op, i| {
        children[i] = Implementation(op, T);
        T = output(children[i], T);
        if (T == End and i + 1 < ops.len) {
            const name = if (@TypeOf(op) == core.Pipe) op.metadata.get("name") else null;
            const label: []const u8 = if (@typeInfo(@TypeOf(name)) == .pointer) name else "this pipe";
            @compileError("nothing can follow " ++ label ++ ": it is a sink");
        }
    }
    return Layout(children, T);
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
    const A = params[params.len - 2] orelse di.Value(Seed);
    if (A == comptime_int or A == comptime_float)
        @compileError(name ++ " cannot tell the type of its state: write the seed as @as(T, seed)");
    if (di.isResource(Seed) and di.Value(Seed) != A)
        @compileError(name ++ " expects a resource of type " ++ @typeName(A));
    return A;
}

pub fn paths(comptime mode: anytype, In: type, comptime ops: anytype) type {
    const route = mode == .route;
    const name = @tagName(mode);
    if (!isTuple(@TypeOf(ops)) or ops.len == 0)
        @compileError(name ++ " expects a tuple of at least one " ++ (if (route) "case" else "pipe") ++ ", found " ++ @typeName(@TypeOf(ops)));
    var children: [ops.len]type = undefined;
    var Out: type = End;
    for (ops, 0..) |op, i| {
        const is_case = @typeInfo(@TypeOf(op)) == .@"struct" and @hasField(@TypeOf(op), "predicate");
        if (route) {
            if (!is_case) @compileError("route expects cases: wrap each pipe in when(predicate, pipe) or otherwise(pipe)");
            const fallback = @TypeOf(op.predicate) == @TypeOf(null);
            if (fallback and i + 1 < ops.len) @compileError("otherwise takes every item, so no case after it is reached: put it last");
            if (!fallback) assertPredicate("when", di.Output(op.predicate, &.{In}));
        } else if (is_case) @compileError("branch gives every path each item: use route for when and otherwise");
        children[i] = Implementation(if (route) op.pipe else op, In);
        const T = output(children[i], In);
        if (T == End) continue;
        if (Out != End and Out != T)
            @compileError(name ++ " expects its paths to emit one type, found " ++ @typeName(Out) ++ " and " ++ @typeName(T));
        Out = T;
    }
    return Layout(children, Out);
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

/// Only dependency bindings need sorting. A tuple of sources or pipes
/// acquires in declaration order and releases in reverse.
pub fn dependencyOrder(Env: type, comptime needs: []const []const type) [needs.len]usize {
    const keys = fields(Env);
    var ready: [keys.len]bool = @splat(false);
    ready[needs.len] = true; // Stop is provided by run.
    var result: [needs.len]usize = undefined;
    for (keys, 0..) |T, i| {
        if (std.mem.indexOfScalar(type, keys[0..i], T) != null)
            @compileError("run expects one dependency of type " ++ @typeName(T) ++ ", found two");
    }
    for (&result) |*next| {
        find: for (needs, 0..) |deps, i| {
            if (ready[i]) continue;
            for (deps) |T| {
                const j = std.mem.indexOfScalar(type, keys, T) orelse @compileError("missing dependency of type " ++ @typeName(T));
                if (!ready[j]) continue :find;
            }
            ready[i] = true;
            next.* = i;
            break;
        } else @compileError("circular resource dependencies");
    }
    return result;
}
