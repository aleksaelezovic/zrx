//! A small factory for operators that emit zero or one item per push.
//! Operators with many outputs use the same downstream handle directly.
const di = @import("di.zig");
const core = @import("pipe.zig");
const Flow = core.Flow;
const End = core.End;

pub fn Step(In: type, Out: type) type {
    return struct {
        output: union(enum) { skip, emit: if (Out == End) void else Out } = .skip,
        flow: Flow = .more,

        pub fn emit(value: Out) @This() {
            return .{ .output = .{ .emit = value } };
        }

        pub fn push(state: anytype, item: In, out: anytype) !Flow {
            const next: @This() = try state.step(item);
            if (Out != End) switch (next.output) {
                .skip => {},
                .emit => |value| if (try out.push(value) == .done) return .done,
            };
            return next.flow;
        }
    };
}

pub fn map(comptime f: anytype) Unary("map", f, .replace) {
    return .{ .settings = {} };
}
pub fn tap(comptime f: anytype) Unary("tap", f, .keep) {
    return .{ .settings = {} };
}
pub fn filter(comptime f: anytype) Unary("filter", f, .skip_unless) {
    return .{ .settings = {} };
}
pub fn takeWhile(comptime f: anytype) Unary("takeWhile", f, .stop_unless) {
    return .{ .settings = {} };
}
pub fn forEach(comptime f: anytype) Unary("forEach", f, .consume) {
    return .{ .settings = {} };
}
pub fn drain() Unary("drain", discard, .consume) {
    return .{ .settings = {} };
}
fn discard(_: anytype) void {}

fn Unary(comptime label: []const u8, comptime f: anytype, comptime action: enum { replace, keep, skip_unless, stop_unless, consume }) type {
    return core.Define(void, Single, .{ .name = label, .handler = f, .intent = action });
}

fn Single(In: type, _: type, comptime spec: anytype) type {
    const name = spec.name;
    const action = spec.intent;
    const stops = action == .stop_unless;
    const Call = di.Bound(spec.handler, &.{In});
    switch (action) {
        .replace => if (Call.Output == void) @compileError("map needs a value, use tap or forEach for effects"),
        .skip_unless, .stop_unless => if (Call.Output != bool) @compileError(name ++ " expects a bool predicate"),
        .keep, .consume => if (Call.Output != void) @compileError(name ++ " expects a void handler"),
    }
    return struct {
        pub const meta: core.Metadata = .{ .name = name };
        pub const Output = switch (action) {
            .replace => Call.Output,
            .consume => End,
            else => In,
        };
        const Next = Step(In, Output);
        pub const push = Next.push;

        call: Call,
        stopped: if (stops) bool else void = if (stops) false else {},

        pub fn init(self: *@This(), _: void, env: anytype) void {
            self.* = .{ .call = .init(env) };
        }

        pub fn step(self: *@This(), item: In) !Next {
            if (stops and self.stopped) return .{ .flow = .done };
            const result = try self.call.call(.{item});
            switch (action) {
                .replace => return Next.emit(result),
                .keep => return Next.emit(item),
                .consume => return .{},
                .skip_unless => return if (result) Next.emit(item) else .{},
                .stop_unless => {
                    if (result) return Next.emit(item);
                    self.stopped = true;
                    return .{ .flow = .done };
                },
            }
        }
    };
}

pub fn take(n: usize) core.Define(usize, Prefix, .take) {
    return .{ .settings = n };
}
pub fn skip(n: usize) core.Define(usize, Prefix, .skip) {
    return .{ .settings = n };
}

fn Prefix(In: type, _: type, comptime mode: enum { take, skip }) type {
    const name = @tagName(mode);
    return struct {
        pub const meta: core.Metadata = .{ .name = name };
        pub const Output = In;
        const Next = Step(In, In);
        pub const push = Next.push;
        left: usize,

        pub fn init(self: *@This(), count: usize, _: anytype) void {
            self.left = count;
        }

        pub fn step(self: *@This(), item: In) !Next {
            if (self.left == 0) return if (mode == .take) .{ .flow = .done } else Next.emit(item);
            self.left -= 1;
            if (mode == .skip) return .{};
            return .{ .output = .{ .emit = item }, .flow = if (self.left == 0) .done else .more };
        }
    };
}

pub fn scan(seed: anytype, comptime f: anytype) Reduce(.scan, @TypeOf(seed), f) {
    return .{ .settings = seed };
}
pub fn fold(seed: anytype, comptime f: anytype) Reduce(.fold, @TypeOf(seed), f) {
    return .{ .settings = seed };
}

fn Reduce(comptime mode: enum { scan, fold }, Seed: type, comptime f: anytype) type {
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len < 2) @compileError("reducer must take a state and an item");
    const A = params[params.len - 2] orelse Seed;
    if (A == comptime_int or A == comptime_float) @compileError("give the seed a type with @as(T, seed)");
    return core.Define(A, Accumulator, .{ .mode = mode, .handler = f });
}

fn Accumulator(In: type, A: type, comptime spec: anytype) type {
    const mode = spec.mode;
    const name = @tagName(mode);
    const Call = di.Bound(spec.handler, &.{ A, In });
    if (Call.Output != A) @compileError(name ++ " expects the reducer to return its state type");
    return struct {
        pub const meta: core.Metadata = .{ .name = name, .finish = if (mode == .fold) .flush else .forward };
        pub const Output = A;
        const Next = Step(In, A);
        pub const push = Next.push;

        call: Call,
        state: A,

        pub fn init(self: *@This(), seed: A, env: anytype) void {
            self.* = .{ .state = seed, .call = .init(env) };
        }

        pub fn step(self: *@This(), item: In) !Next {
            self.state = try self.call.call(.{ self.state, item });
            return if (mode == .scan) Next.emit(self.state) else .{};
        }

        pub fn finish(self: *@This(), out: anytype) !void {
            _ = try out.push(self.state);
        }
    };
}

pub fn flatten() core.Define(void, Flatten, {}) {
    return .{ .settings = {} };
}

fn Flatten(In: type, _: type, _: void) type {
    return struct {
        pub const meta: core.Metadata = .{ .name = "flatten" };
        pub const Output = @import("std").meta.Elem(In);
        pub fn push(_: *@This(), items: In, out: anytype) !Flow {
            for (items) |item| if (try out.push(item) == .done) return .done;
            return .more;
        }
    };
}
