const std = @import("std");

pub fn handler(comptime f: anytype, comptime arity: usize) void {
    if (@typeInfo(@TypeOf(f)) != .@"fn")
        @compileError("expected a handler function, found " ++ @typeName(@TypeOf(f)));
    if (@typeInfo(@TypeOf(f)).@"fn".param_types.len != arity)
        @compileError(std.fmt.comptimePrint("expected a handler with {d} parameters", .{arity}));
}

pub fn input(comptime f: anytype, In: type) void {
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    handled(In, params[params.len - 1]);
}

fn fallible(T: type) bool {
    return @typeInfo(T) == .error_union or @typeInfo(T) == .error_set;
}

pub fn handled(In: type, declared: ?type) void {
    if (!fallible(In)) return;
    // Zig checks the actual coercion, including inferred error sets.
    if (declared) |T| if (fallible(T)) return;
    @compileError("unhandled error item: consume it with an explicitly typed handler");
}

pub fn element(In: type) type {
    switch (@typeInfo(In)) {
        .pointer => |p| if (p.size == .slice or (p.size == .one and @typeInfo(p.child) == .array))
            return std.meta.Elem(In),
        .array => return std.meta.Elem(In),
        else => {},
    }
    @compileError("flatten expects slices or arrays, found " ++ @typeName(In));
}
