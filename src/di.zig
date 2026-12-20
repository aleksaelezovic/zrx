//! Dependencies are keyed by exact type and resolved once, when a run
//! constructs its state. Nothing is looked up per item.
const std = @import("std");

/// Branch quota for the comptime entry points.
pub const quota = 100_000;

pub fn isTuple(T: type) bool {
    return @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple;
}

pub fn types(T: type) []const type {
    return @typeInfo(T).@"struct".field_types;
}

pub fn check(Env: type) void {
    if (!isTuple(Env)) @compileError("run expects a tuple of dependencies, found " ++ @typeName(Env));
    for (types(Env), 0..) |T, i| {
        if (std.mem.indexOfScalar(type, types(Env)[0..i], T) != null)
            @compileError("run expects one dependency of type " ++ @typeName(T) ++ ", found two");
    }
}

pub fn get(env: anytype, T: type) T {
    const index = comptime std.mem.indexOfScalar(type, types(@TypeOf(env)), T) orelse
        @compileError("run was given no " ++ @typeName(T) ++ ", which the pipe or its source asks for: add one to its dependencies");
    return env[index];
}

/// A handler with its dependencies. The trailing parameters are `Args`,
/// the data an operator calls it with. The ones before are dependencies.
pub fn Bound(comptime f: anytype, Args: []const type) type {
    if (@typeInfo(@TypeOf(f)) != .@"fn") @compileError("expected a handler function, found " ++ @typeName(@TypeOf(f)));
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len < Args.len) @compileError("the handler takes fewer parameters than the operator has data for it");
    const keys = blk: {
        var keys: [params.len - Args.len]type = undefined;
        for (&keys, 0..) |*key, i| key.* = params[i] orelse @compileError("give each dependency of a handler a concrete type");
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
