//! Compile-time rules for pipes, sources and bindings. Zig checks the calls themselves.
const std = @import("std");
const types = @import("types.zig");

pub fn sequence(Ops: type) void {
    const stages = types.tupleFields(Ops) orelse
        @compileError("expected a pipe or a tuple of pipes, found " ++ @typeName(Ops));
    if (stages.len == 0)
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
    const params = @typeInfo(@TypeOf(Source.run)).@"fn".param_types;
    if (params.len != 2)
        @compileError(@typeName(Source) ++ " must declare run(self, ctx) void. Use ctx.get(T) for dependencies");
}

pub fn sourceResult(Result: type) void {
    if (Result != void)
        @compileError("source run must return void: push errors as items through ctx.push");
}

pub fn fromValue(T: type) void {
    switch (@typeInfo(T)) {
        .comptime_int, .comptime_float, .enum_literal, .null, .undefined, .type, .@"fn" => @compileError("fromValue expects a concrete item type, such as @as(u32, 42)"),
        else => {},
    }
}

pub fn iterator(Pointer: type) void {
    const info = @typeInfo(Pointer);
    if (info != .pointer or info.pointer.size != .one or info.pointer.attrs.@"const" or
        !std.meta.hasFn(info.pointer.child, "next"))
        @compileError("fromIterator expects a mutable pointer to an iterator with next");

    const Cursor = info.pointer.child;
    const params = @typeInfo(@TypeOf(Cursor.next)).@"fn".param_types;
    // A by-value next would advance a fresh copy on every call.
    if (params.len != 1 or params[0] == Cursor)
        @compileError("iterator next must take the cursor by pointer");
}

pub fn concat(sources: []const type) void {
    if (sources.len == 0) @compileError("concat expects a nonempty tuple of sources");
    for (sources) |S| {
        source(S);
        if (S.Item != sources[0].Item)
            @compileError("concat expects the same item type, found " ++ @typeName(sources[0].Item) ++ " and " ++ @typeName(S.Item));
    }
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
