//! Infer item types and read source, handler and binding signatures at comptime.
const std = @import("std");
const Emit = @import("pipe.zig").Emit;

// Pipe declarations, DI trees and lazy sequence resolution can each start
// a separate comptime evaluation.
pub const branch_quota = 100_000;

// Only inside @TypeOf. A call expression preserves the argument type without
// asking Zig to coerce a comptime undefined error into an error union.
pub fn sample(T: type) T {
    unreachable;
}

pub fn Input(Item: ?type) type {
    return Item orelse @compileError("nothing can follow a sink");
}

pub fn Output(Apply: type, Flush: type) ?type {
    if (Apply != void and Flush != void and Flush != Apply)
        @compileError("flush must emit the same item type as apply");
    const Result = if (Apply == void) Flush else Apply;
    if (Result == void) return null;
    if (@typeInfo(Result) != .@"union" or !@hasDecl(Result, "Item") or Result != Emit(Result.Item))
        @compileError("a transform must return Emit(T) or void");
    return Result.Item;
}

// Elem also accepts types that cannot be iterated, such as optional slices.
pub fn Element(In: type) type {
    switch (@typeInfo(In)) {
        .array => |a| return a.child,
        .pointer => |p| if (p.size == .slice or (p.size == .one and @typeInfo(p.child) == .array))
            return std.meta.Elem(In),
        else => {},
    }
    @compileError("flatten expects slices or arrays, found " ++ @typeName(In));
}

pub fn RangeCounter(T: type) type {
    if (@typeInfo(T) != .int) @compileError("range expects an integer type, found " ++ @typeName(T));
    // The counter must represent the increment even when T cannot.
    return if (T == i1 or T == u0) i8 else T;
}

// Strip one optional layer while preserving any enclosing error set.
pub fn OptionalItem(comptime producer: []const u8, Result: type) type {
    const info = @typeInfo(Result);
    const Maybe = if (info == .error_union) info.error_union.payload else Result;
    if (@typeInfo(Maybe) != .optional)
        @compileError(producer ++ " must return ?T or E!?T");
    const T = std.meta.Child(Maybe);
    return if (info == .error_union) info.error_union.error_set!T else T;
}

pub fn parameters(comptime f: anytype, comptime arity: usize) []const ?type {
    if (@typeInfo(@TypeOf(f)) != .@"fn")
        @compileError("expected a handler function, found " ++ @typeName(@TypeOf(f)));
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len < arity)
        @compileError(std.fmt.comptimePrint("expected a handler with at least {d} parameters", .{arity}));

    return params;
}

pub fn tupleFields(T: type) ?[]const type {
    const info = @typeInfo(T);
    if (info != .@"struct" or !info.@"struct".is_tuple) return null;
    return info.@"struct".field_types;
}

/// A declaration such as reader can contribute several ordinary bindings.
pub const BindingGroup = struct { members: type };

pub fn bindings(T: type) []const type {
    const fields = tupleFields(T) orelse @compileError("dependencies must be a tuple");
    var flat: []const type = &.{};
    for (fields) |B| {
        if (tupleFields(B) != null) {
            flat = flat ++ bindings(B);
        } else if (@typeInfo(B) == .@"struct" and @hasDecl(B, "zrx_bindings") and @TypeOf(B.zrx_bindings) == BindingGroup) {
            flat = flat ++ bindings(B.zrx_bindings.members);
        } else {
            flat = flat ++ [_]type{B};
        }
    }
    return flat;
}

pub fn Concrete(T: ?type) type {
    return T orelse @compileError("give leading dependency parameters a concrete type");
}

pub fn isFallible(T: type) bool {
    return @typeInfo(T) == .error_union or @typeInfo(T) == .error_set;
}
