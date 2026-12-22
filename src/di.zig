//! Leading parameters come from the run. Trailing arguments come from the caller.
const std = @import("std");
const types = @import("utils.zig");
const fields = types.fields;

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

/// A declaration, like Pipe. Each use gets independent storage for T.
pub fn Resource(T: type) type {
    return struct {
        pub const zrx_resource = T;
        implementation: type = T,
        needs: []const type = &.{},

        pub fn acquire(comptime self: @This(), out: *T, ctx: anytype) !void {
            try self.implementation.acquire(out, ctx);
        }

        pub fn release(comptime self: @This(), out: *T, ctx: anytype) void {
            self.implementation.release(out, ctx);
        }
    };
}

pub fn resource(T: type, comptime open: anytype, comptime close: anytype) Resource(T) {
    const R = @typeInfo(@TypeOf(open)).@"fn".return_type orelse @compileError("give acquire a concrete return type");
    const fallible = R != T and @typeInfo(R) == .error_union;
    const result = if (fallible) @typeInfo(R).error_union.payload else R;
    const in_place = result == void and T != void;
    if (!in_place and result != T) @compileError("acquire must return T or initialize *T");
    const cleanup = @TypeOf(close) != @TypeOf(null);
    if (cleanup and Output(close, &.{*T}) != void) @compileError("resource release must return void");

    return .{
        .needs = fields(Dependencies(open, @intFromBool(in_place))) ++
            (if (cleanup) fields(Dependencies(close, 1)) else &[_]type{}),
        .implementation = struct {
            pub fn acquire(out: *T, ctx: anytype) !void {
                const acquired = ctx.call(open, if (in_place) .{out} else .{});
                const value = if (fallible) try acquired else acquired;
                if (!in_place) out.* = value;
            }

            pub fn release(out: *T, ctx: anytype) void {
                if (cleanup) ctx.call(close, .{out});
            }
        },
    };
}

pub fn isResource(T: type) bool {
    return types.decl(T, "zrx_resource");
}

pub fn Value(T: type) type {
    return if (isResource(T)) T.zrx_resource else T;
}

pub fn acquire(input: anytype, out: *Value(@TypeOf(input)), ctx: anytype) !void {
    if (comptime isResource(@TypeOf(input))) return input.acquire(out, ctx);
    out.* = input;
}

pub fn release(input: anytype, out: *Value(@TypeOf(input)), ctx: anytype) void {
    if (comptime isResource(@TypeOf(input))) input.release(out, ctx);
}

pub fn Values(Inputs: type) type {
    var values: [fields(Inputs).len]type = undefined;
    for (fields(Inputs), 0..) |T, i| values[i] = Value(T);
    return @Tuple(&values);
}

/// Acquire a tuple in order. On failure only the completed entries are released.
pub fn acquireAll(inputs: anytype, out: anytype, ctx: anytype, comptime order: ?[]const usize) !void {
    var ready: usize = 0;
    errdefer releaseFirst(inputs, out, ctx, order, ready);
    inline for (0..inputs.len) |n| {
        const i = if (order) |list| list[n] else n;
        try acquire(inputs[i], &out[i], ctx);
        ready += 1;
    }
}

pub fn releaseAll(inputs: anytype, out: anytype, ctx: anytype, comptime order: ?[]const usize) void {
    releaseFirst(inputs, out, ctx, order, inputs.len);
}

fn releaseFirst(inputs: anytype, out: anytype, ctx: anytype, comptime order: ?[]const usize, ready: usize) void {
    inline for (0..inputs.len) |n| {
        const j = inputs.len - 1 - n;
        const i = if (order) |list| list[j] else j;
        if (j < ready) release(inputs[i], &out[i], ctx);
    }
}
