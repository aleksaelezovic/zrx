//! Compile-time type checks and tuple construction.
const std = @import("std");
const core = @import("pipe.zig");
const di = @import("di.zig");
const Pipe = core.Pipe;

pub fn isTuple(T: type) bool {
    return @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple;
}

pub fn assertRun(comptime p: Pipe, Source: type, Deps: type) void {
    if (@typeInfo(Source) != .@"struct" or !@hasDecl(Source, "Item") or !@hasDecl(Source, "run"))
        @compileError("run expects a source first, such as fromSlice(items), found " ++ @typeName(Source));
    if (!isTuple(Deps)) @compileError("run expects a tuple of dependencies, found " ++ @typeName(Deps));
    const T = output(p, Source.Item, di.Env(Deps));
    assertHandled(T, null);
    if (T != void) @compileError("run needs a pipe that ends in a sink, and this one emits " ++ @typeName(T) ++ ": end it with forEach(handler) or drain()");
}

pub fn output(comptime p: Pipe, In: type, Env: type) type {
    const out = p.implementation.output;
    if (@TypeOf(out) == @TypeOf(null)) return In;
    if (@TypeOf(out) != type) return out(In, Env);
    if (out != In and fallible(In) and parameter(p.implementation.push, 3) != core.Step(In))
        assertHandled(In, null);
    return out;
}

pub const Kind = enum { pipe, branch, route };

pub fn pipes(comptime ops: anytype, comptime kind: Kind) [ops.len]Pipe {
    if (!isTuple(@TypeOf(ops)) or ops.len == 0)
        @compileError(@tagName(kind) ++ " expects a tuple of at least one pipe, found " ++ @typeName(@TypeOf(ops)));
    var children: [ops.len]Pipe = undefined;
    for (ops, 0..) |op, i| {
        const is_case = @typeInfo(@TypeOf(op)) == .@"struct" and @hasField(@TypeOf(op), "predicate");
        if (kind == .route) {
            if (!is_case) @compileError("route expects cases: wrap each pipe in when(predicate, pipe) or otherwise(pipe)");
            if (@TypeOf(op.predicate) == @TypeOf(null) and i + 1 < ops.len)
                @compileError("otherwise takes every item, so no case after it is reached: put it last");
        } else if (is_case) @compileError("branch gives every path each item: use route for when and otherwise");
        const child = if (kind == .route) op.pipe else op;
        if (isTuple(@TypeOf(child))) {
            children[i] = core.pipe(child);
        } else if (@TypeOf(child) == Pipe) {
            children[i] = child;
        } else @compileError("expected a pipe or a tuple of pipes, found " ++ @typeName(@TypeOf(child)));
    }
    return children;
}

pub fn parallel(comptime children: []const Pipe) bool {
    for (children) |child| if (child.implementation.parallel) return true;
    return false;
}

// A state factory delays the layout of input buffers until run knows In.
pub fn Initial(comptime p: Pipe, In: type, Env: type, Out: type) type {
    const state = p.implementation.state;
    return struct {
        pub const value = switch (@typeInfo(@TypeOf(state))) {
            .@"fn" => |f| di.Resource(if (f.param_types.len == 2) state(In, Env) else state(In, Env, Out)){},
            else => state,
        };
    };
}

pub fn Paths(comptime children: []const Pipe, In: type, Env: type, Out: type) type {
    return struct {
        pub const initial = blk: {
            var fields: [children.len]type = undefined;
            for (children, 0..) |child, i| fields[i] = @TypeOf(Initial(child, In, Env, if (child.implementation.parallel) Out else void).value);
            var values: @Tuple(&fields) = undefined;
            for (children, 0..) |child, i| values[i] = Initial(child, In, Env, if (child.implementation.parallel) Out else void).value;
            break :blk values;
        };
    };
}

pub fn fallible(T: type) bool {
    return @typeInfo(T) == .error_union or @typeInfo(T) == .error_set;
}

pub fn parameter(comptime f: anytype, comptime from_end: usize) ?type {
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    return if (params.len < from_end) null else params[params.len - from_end];
}

pub fn assertHandled(In: type, declared: ?type) void {
    if (!fallible(In)) return;
    // Zig checks the actual coercion, including inferred error sets.
    if (declared) |T| if (fallible(T)) return;
    @compileError("unhandled error item: consume it with an explicitly typed handler");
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

pub fn element(In: type, _: type) type {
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
