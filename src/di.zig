//! Resolve leading handler arguments by exact type once, at construction.
const std = @import("std");

pub fn types(T: type) []const type {
    return @typeInfo(T).@"struct".field_types;
}

pub fn check(Env: type) void {
    if (@typeInfo(Env) != .@"struct" or !@typeInfo(Env).@"struct".is_tuple)
        @compileError("run expects a tuple of dependencies");
    for (types(Env), 0..) |T, i| {
        if (std.mem.indexOfScalar(type, types(Env)[0..i], T) != null)
            @compileError("run expects one dependency of type " ++ @typeName(T));
    }
}

pub fn get(env: anytype, T: type) T {
    const index = comptime std.mem.indexOfScalar(type, types(@TypeOf(env)), T) orelse
        @compileError("pass a " ++ @typeName(T) ++ " to run");
    return env[index];
}

pub fn Bound(comptime f: anytype, Args: []const type) type {
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len < Args.len) @compileError("handler has too few data parameters");
    const keys = blk: {
        var keys: [params.len - Args.len]type = undefined;
        for (&keys, 0..) |*key, i| key.* = params[i] orelse @compileError("give each dependency a concrete type");
        break :blk keys;
    };
    const Storage = blk: {
        var unique: [keys.len]type = undefined;
        var n = 0;
        for (keys) |T| {
            if (std.mem.indexOfScalar(type, unique[0..n], T) != null) continue;
            unique[n] = T;
            n += 1;
        }
        break :blk @Tuple(unique[0..n]);
    };
    const R = @TypeOf(@call(.auto, f, @as(@Tuple(&keys ++ Args), undefined)));
    const Result = if (@typeInfo(R) == .error_union) R else error{}!R;

    return struct {
        pub const Output = @typeInfo(Result).error_union.payload;
        deps: Storage,

        pub fn init(env: anytype) @This() {
            var bound: @This() = undefined;
            inline for (comptime types(Storage), 0..) |T, i| bound.deps[i] = get(env, T);
            return bound;
        }

        pub inline fn call(self: *const @This(), args: @Tuple(Args)) Result {
            var leading: @Tuple(&keys) = undefined;
            inline for (keys, 0..) |T, i| leading[i] = get(self.deps, T);
            return @call(.auto, f, leading ++ args);
        }
    };
}
