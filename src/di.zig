//! Leading parameters come from the run. Trailing arguments come from the caller.
const std = @import("std");
const utils = @import("utils.zig");
const types = utils.fields;

pub fn assertDependencies(Env: type) void {
    for (types(Env), 0..) |T, i| {
        if (std.mem.indexOfScalar(type, types(Env)[0..i], T) != null)
            @compileError("run expects one dependency of type " ++ @typeName(T) ++ ", found two");
    }
}

pub fn get(ctx: anytype, T: type) T {
    const env = ctx.deps;
    const index = comptime std.mem.indexOfScalar(type, types(@TypeOf(env.*)), T) orelse
        @compileError("run was given no " ++ @typeName(T) ++ ", which the pipe or its source asks for: add one to its dependencies");
    return env.*[index];
}

fn Dependencies(comptime f: anytype, arity: usize) type {
    if (@typeInfo(@TypeOf(f)) != .@"fn") @compileError("expected a handler function, found " ++ @typeName(@TypeOf(f)));
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len < arity) @compileError("the handler takes fewer parameters than the operator has data for it");
    var keys: [params.len - arity]type = undefined;
    for (&keys, 0..) |*key, i| key.* = params[i] orelse @compileError("give each dependency of a handler a concrete type");
    return @Tuple(&keys);
}

/// Preserve the complete result, including any error union.
pub fn Output(comptime f: anytype, Args: []const type) type {
    const D = Dependencies(f, Args.len);
    return @TypeOf(@call(.auto, f, @as(@Tuple(types(D) ++ Args), undefined)));
}

pub inline fn call(ctx: anytype, comptime f: anytype, args: anytype) Output(f, types(@TypeOf(args))) {
    var leading: Dependencies(f, args.len) = undefined;
    inline for (comptime types(@TypeOf(leading)), 0..) |T, i| leading[i] = ctx.get(T);
    return @call(.auto, f, leading ++ args);
}
