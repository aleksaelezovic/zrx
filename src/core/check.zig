//! Compile-time checks for handlers and item types.
const std = @import("std");
const di = @import("di.zig");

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

pub fn handlerInput(In: type, comptime f: anytype) void {
    assertHandled(In, parameter(f, 1));
}

pub fn Accumulator(comptime name: []const u8, comptime seed: anytype, comptime f: anytype) type {
    if (@typeInfo(@TypeOf(f)) != .@"fn") @compileError(name ++ " expects a reducer function, found " ++ @typeName(@TypeOf(f)));
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len < 2) @compileError(name ++ " expects a reducer that takes the state and an item");
    const Seed = di.State(seed);
    const A = params[params.len - 2] orelse Seed;
    if (A == comptime_int or A == comptime_float)
        @compileError(name ++ " cannot tell the type of its state: write the seed as @as(T, seed)");
    if (@TypeOf(seed) == type and Seed != A)
        @compileError(name ++ " expects an initial state of type " ++ @typeName(A));
    return A;
}
