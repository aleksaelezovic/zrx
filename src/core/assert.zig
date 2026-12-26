//! Compile-time rules specific to pipes. Zig checks the calls themselves.
const std = @import("std");
const types = @import("types.zig");

pub fn sequence(Ops: type) void {
    const info = @typeInfo(Ops);
    if (info != .@"struct" or !info.@"struct".is_tuple)
        @compileError("expected a pipe or a tuple of pipes, found " ++ @typeName(Ops));
    if (info.@"struct".field_types.len == 0)
        @compileError("pipe expects a tuple of at least one pipe, found " ++ @typeName(Ops));
}

pub fn transform(H: type) void {
    if (@typeInfo(H) != .@"struct" or !@hasDecl(H, "apply"))
        @compileError("transform requires a struct with an apply method");
    if (std.meta.hasFn(H, "finish") and !@hasDecl(H, "flush"))
        @compileError("transform handlers use flush() instead of finish()");
}

pub fn source(Source: type) void {
    if (!std.meta.hasFn(Source, "run") or !@hasDecl(Source, "Item"))
        @compileError("run expects a source, such as fromSlice(items), found " ++ @typeName(Source));
}

pub fn terminated(Item: ?type) void {
    if (Item != null) @compileError("end the pipe with forEach");
}

pub fn handled(In: type, declared: ?type) void {
    if (!types.isFallible(In)) return;
    if (declared) |T| if (types.isFallible(T)) return;
    @compileError("unhandled error item: consume it with an explicitly typed handler");
}

pub fn mapResult(Result: type) void {
    if (Result == void)
        @compileError("map expects a handler that returns a value: use forEach for an effect");
}

pub fn foldState(State: type) void {
    if (State == comptime_int or State == comptime_float)
        @compileError("fold cannot tell the type of its state: write the seed as @as(T, seed)");
}

pub fn foldResult(State: type, Result: type) void {
    // Assignment alone would silently widen a narrower result.
    if (Result != State)
        @compileError("fold expects a reducer that returns its state, a " ++ @typeName(State) ++ ", found one that returns " ++ @typeName(Result));
}

pub fn binding(previous: []const type, T: type) void {
    switch (@typeInfo(T)) {
        .type, .comptime_int, .comptime_float, .enum_literal, .null, .undefined, .noreturn, .void => @compileError("give the dependency a concrete value type"),
        else => {},
    }
    if (std.mem.indexOfScalar(type, previous, T) != null)
        @compileError("duplicate dependency of type " ++ @typeName(T));
}

pub fn resourceCycle() noreturn {
    @compileError("circular resource dependencies");
}

pub fn missingDefault(H: type, comptime field: []const u8) noreturn {
    @compileError("missing default for " ++ @typeName(H) ++ "." ++ field);
}

pub fn resource(T: type, Close: type, comptime by_ref: bool) void {
    if (T == void) @compileError("acquire must return a value");
    if (Close.Result(&.{if (by_ref) *T else T}) != void)
        @compileError("release must return void");
}
