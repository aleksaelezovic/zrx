//! Leading parameters come from the run. Trailing arguments come from the caller.
const std = @import("std");
const fields = @import("utils.zig").fields;

fn assertDependencies(Env: type) void {
    const keys = fields(Env);
    for (keys, 0..) |T, i| {
        if (std.mem.indexOfScalar(type, keys[0..i], T) != null)
            @compileError("run expects one dependency of type " ++ @typeName(T) ++ ", found two");
    }
}

pub fn get(ctx: anytype, T: type) T {
    const index = comptime std.mem.indexOfScalar(type, fields(@TypeOf(ctx.deps)), T) orelse
        @compileError("run was given no " ++ @typeName(T) ++ ", which the pipe or its source asks for: add one to its dependencies");
    return ctx.deps[index];
}

fn Dependencies(comptime f: anytype, comptime arity: usize) type {
    if (@typeInfo(@TypeOf(f)) != .@"fn") @compileError("expected a handler function, found " ++ @typeName(@TypeOf(f)));
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len < arity) @compileError("the handler takes fewer parameters than the operator has data for it");
    var keys: [params.len - arity]type = undefined;
    for (&keys, 0..) |*key, i| key.* = params[i] orelse @compileError("give each dependency of a handler a concrete type");
    return @Tuple(&keys);
}

/// Preserve the complete result, including any error union.
pub fn Output(comptime f: anytype, Args: []const type) type {
    const Params = @Tuple(fields(Dependencies(f, Args.len)) ++ Args);
    return @TypeOf(@call(.auto, f, @as(Params, undefined)));
}

pub fn call(ctx: anytype, comptime f: anytype, args: anytype) Output(f, fields(@TypeOf(args))) {
    const Deps = Dependencies(f, args.len);
    var leading: Deps = undefined;
    inline for (comptime fields(Deps), 0..) |T, i| leading[i] = ctx.get(T);
    return @call(.auto, f, leading ++ args);
}

/// A compile-time recipe. The caller owns storage for the entire lifetime.
pub fn Resource(T: type) type {
    return struct {
        pub const Value = T;
        callbacks: type,
    };
}

pub fn resource(T: type, comptime acquireFn: anytype, comptime releaseFn: anytype) Resource(T) {
    const R = @typeInfo(@TypeOf(acquireFn)).@"fn".return_type orelse
        @compileError("resource acquire needs a concrete result type");
    const payload = if (@typeInfo(R) == .error_union) @typeInfo(R).error_union.payload else R;
    const in_place = payload == void and T != void and R != T;
    if (!in_place and R != T and payload != T)
        @compileError("resource acquire must return the resource or initialize it through a pointer");
    if (@TypeOf(releaseFn) != @TypeOf(null) and Output(releaseFn, &.{*T}) != void)
        @compileError("resource release must return void");
    return .{ .callbacks = struct {
        pub const needs = fields(Dependencies(acquireFn, @intFromBool(in_place))) ++
            (if (@TypeOf(releaseFn) == @TypeOf(null)) &[_]type{} else fields(Dependencies(releaseFn, 1)));

        pub fn acquire(ctx: anytype, dest: *T) !void {
            const result = ctx.call(acquireFn, if (in_place) .{dest} else .{});
            const value = if (R != T and @typeInfo(R) == .error_union) try result else result;
            if (!in_place) dest.* = value;
        }

        pub fn release(ctx: anytype, dest: *T) void {
            if (@TypeOf(releaseFn) != @TypeOf(null)) ctx.call(releaseFn, .{dest});
        }
    } };
}

pub fn isResource(R: type) bool {
    return @typeInfo(R) == .@"struct" and @hasDecl(R, "Value") and @TypeOf(R.Value) == type and R == Resource(R.Value);
}

pub fn Value(R: type) type {
    return if (isResource(R)) R.Value else R;
}

pub fn acquire(value: anytype, dest: *Value(@TypeOf(value)), ctx: anytype) !void {
    if (comptime isResource(@TypeOf(value))) return value.callbacks.acquire(ctx, dest);
    dest.* = value;
}

pub fn release(value: anytype, dest: *Value(@TypeOf(value)), ctx: anytype) void {
    if (comptime isResource(@TypeOf(value))) value.callbacks.release(ctx, dest);
}

/// Plain dependencies are available immediately. Acquire providers only when
/// all dependencies of both callbacks are available, in declaration order on ties.
pub fn Plan(Bindings: type) type {
    const inputs = fields(Bindings);
    var keys: [inputs.len]type = undefined;
    var ready: [inputs.len]bool = undefined;
    var count: usize = 0;
    for (inputs, 0..) |T, i| {
        keys[i] = Value(T);
        ready[i] = !isResource(T);
        if (!ready[i]) count += 1;
    }
    const Env = @Tuple(&keys);
    assertDependencies(Env);
    var order: [count]usize = undefined;
    for (&order) |*next| {
        find: for (inputs, 0..) |_, i| {
            if (ready[i]) continue;
            const r = @as(Bindings, undefined)[i];
            for (r.callbacks.needs) |T| {
                const index = std.mem.indexOfScalar(type, &keys, T) orelse
                    @compileError("resource needs a missing dependency of type " ++ @typeName(T));
                if (!ready[index]) continue :find;
            }
            next.* = i;
            ready[i] = true;
            break;
        } else @compileError("circular resource dependencies");
    }
    const sorted = order;
    return struct {
        pub const Tuple = Env;
        acquired: usize = 0,

        pub fn resolve(self: *@This(), bindings: Bindings, ctx: anytype) !void {
            inline for (bindings, 0..) |binding, i| {
                if (comptime !isResource(@TypeOf(binding))) ctx.deps[i] = binding;
            }
            inline for (sorted) |i| {
                try acquire(bindings[i], &ctx.deps[i], ctx);
                self.acquired += 1;
            }
        }

        pub fn unwind(self: @This(), bindings: Bindings, ctx: anytype) void {
            inline for (0..sorted.len) |n| {
                const j = sorted.len - 1 - n;
                const i = sorted[j];
                if (j < self.acquired) release(bindings[i], &ctx.deps[i], ctx);
            }
        }
    };
}
