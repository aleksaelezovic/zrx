//! Compile-time rules specific to pipes. Zig checks the calls themselves.
const std = @import("std");
const Emit = @import("pipe.zig").Emit;

pub fn pipe(Ops: type) void {
    const info = @typeInfo(Ops);
    if (info != .@"struct" or !info.@"struct".is_tuple)
        @compileError("expected a pipe or a tuple of pipes, found " ++ @typeName(Ops));
    if (info.@"struct".field_types.len == 0)
        @compileError("pipe expects a tuple of at least one pipe, found " ++ @typeName(Ops));
}

pub fn manual(Instance: type) void {
    if (@import("workers.zig").tasks(Instance) > 0)
        @compileError("use run to start and join workers");
}

pub fn workerCount(count: usize) void {
    if (count == 0) @compileError("concurrent needs at least one worker");
}

pub fn capacity(n: usize) void {
    if (n == 0) @compileError("worker needs positive capacity");
}

pub fn buffered(In: type) void {
    if (@sizeOf(In) == 0) @compileError("worker needs a nonzero-sized input type");
}

// Check the declaration even for a pool of one, where the instance can
// specialize to a single queued handoff.
pub fn synchronous(comptime p: @import("pipe.zig").Pipe) void {
    const children = switch (p) {
        .transform, .flatten => return,
        .pipe => |stages| stages,
        .fork_join => |fork| if (fork.source.starts_workers)
            @compileError("concurrent expects a synchronous body")
        else
            fork.children,
    };
    for (children) |child| synchronous(child);
}

pub fn branch(Paths: type) void {
    const info = @typeInfo(Paths);
    if (info != .@"struct")
        @compileError("branch expects a tuple or named paths, found " ++ @typeName(Paths));
    if (info.@"struct".field_types.len == 0)
        @compileError("branch expects a tuple of at least one pipe, found " ++ @typeName(Paths));
}

pub fn route(comptime cases: anytype) void {
    const info = @typeInfo(@TypeOf(cases));
    if (info != .@"struct" or !info.@"struct".is_tuple or cases.len == 0)
        @compileError("route expects a nonempty tuple of cases");
    for (cases, 0..) |case, i| {
        if (@TypeOf(case) != @import("pipe.zig").Case)
            @compileError("route expects when(predicate, path) or otherwise(path)");
        if (case.unconditional() and i + 1 != cases.len)
            @compileError("otherwise must be the last case");
    }
}

pub fn exhaustive(In: type, fallback: bool) void {
    if (fallible(In) and !fallback)
        @compileError("route needs otherwise to handle every error item");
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

pub fn input(Item: ?type) type {
    return Item orelse @compileError("nothing can follow a sink");
}

pub fn terminated(Item: ?type) void {
    if (Item != null) @compileError("end the pipe with forEach");
}

pub fn output(Apply: type, Flush: type) ?type {
    if (Flush != void and Flush != Apply)
        @compileError("flush must emit the same item type as apply");
    if (Apply == void) return null;
    if (@typeInfo(Apply) != .@"union" or !@hasDecl(Apply, "Item") or Apply != Emit(Apply.Item))
        @compileError("a transform must return Emit(T) or void");
    return Apply.Item;
}

// Elem also accepts types that cannot be iterated, such as optional slices.
pub fn element(In: type) type {
    switch (@typeInfo(In)) {
        .array => |a| return a.child,
        .pointer => |p| if (p.size == .slice or (p.size == .one and @typeInfo(p.child) == .array))
            return std.meta.Elem(In),
        else => {},
    }
    @compileError("flatten expects slices or arrays, found " ++ @typeName(In));
}

pub fn handler(comptime f: anytype, comptime arity: usize) []const ?type {
    if (@typeInfo(@TypeOf(f)) != .@"fn")
        @compileError("expected a handler function, found " ++ @typeName(@TypeOf(f)));
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len < arity)
        @compileError(std.fmt.comptimePrint("expected a handler with at least {d} parameters", .{arity}));

    return params;
}

pub fn handled(In: type, declared: ?type) void {
    if (!fallible(In)) return;
    if (declared) |T| if (fallible(T)) return;
    @compileError("unhandled error item: consume it with an explicitly typed handler");
}

fn fallible(T: type) bool {
    return @typeInfo(T) == .error_union or @typeInfo(T) == .error_set;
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

pub fn predicate(T: type) void {
    if (T != bool) @compileError("when expects a bool predicate, found " ++ @typeName(T));
}

pub fn routeOutput(Expected: type, Actual: type) void {
    if (Expected != Actual)
        @compileError("route cases emit different types: map them to a common type");
}

pub fn branchOutput(Expected: type, Actual: type) void {
    if (Expected != Actual)
        @compileError("branch paths emit " ++ @typeName(Expected) ++ " and " ++ @typeName(Actual) ++
            ". Name the paths for a tagged union or map them to a common type");
}

pub fn emitting(comptime name: []const u8, Output: ?type) type {
    return Output orelse @compileError("named branch path ." ++ name ++ " must emit a value");
}

pub fn bindings(T: type) []const type {
    if (@typeInfo(T) != .@"struct" or !@typeInfo(T).@"struct".is_tuple)
        @compileError("dependencies must be a tuple");
    return @typeInfo(T).@"struct".field_types;
}

pub fn binding(previous: []const type, T: type) void {
    switch (@typeInfo(T)) {
        .type, .comptime_int, .comptime_float, .enum_literal, .null, .undefined, .noreturn, .void => @compileError("give the dependency a concrete value type"),
        else => {},
    }
    if (std.mem.indexOfScalar(type, previous, T) != null)
        @compileError("duplicate dependency of type " ++ @typeName(T));
}

pub fn concrete(T: ?type) type {
    return T orelse @compileError("give leading dependency parameters a concrete type");
}

pub fn provider(types: []const type, T: type) usize {
    return std.mem.indexOfScalar(type, types, T) orelse
        @compileError("missing dependency of type " ++ @typeName(T));
}

pub fn resourceCycle() noreturn {
    @compileError("circular resource dependencies");
}

pub fn missingDefault(H: type, comptime field: []const u8) noreturn {
    @compileError("missing default for " ++ @typeName(H) ++ "." ++ field);
}

pub fn resource(T: type, Close: type) void {
    if (T == void) @compileError("acquire must return a value");
    if (Close.Result(&.{T}) != void)
        @compileError("release must return void");
}
