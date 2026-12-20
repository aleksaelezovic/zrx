//! A small factory for operators that emit zero or one item per push.
//! Operators with many outputs use the same downstream handle directly.
const di = @import("di.zig");
const core = @import("pipe.zig");
const Flow = core.Flow;
const End = core.End;

pub fn Step(Out: type) type {
    return struct {
        output: ?(if (Out == End) void else Out) = null,
        flow: Flow = .more,

        pub fn emit(value: Out) @This() {
            return .{ .output = value };
        }
    };
}

const Action = enum { map, tap, filter, takeWhile, forEach, drain };

pub fn map(comptime f: anytype) Unary(.map, f) {
    return .{ .settings = {} };
}
pub fn tap(comptime f: anytype) Unary(.tap, f) {
    return .{ .settings = {} };
}
pub fn filter(comptime f: anytype) Unary(.filter, f) {
    return .{ .settings = {} };
}
pub fn takeWhile(comptime f: anytype) Unary(.takeWhile, f) {
    return .{ .settings = {} };
}
pub fn forEach(comptime f: anytype) Unary(.forEach, f) {
    return .{ .settings = {} };
}
pub fn drain() Unary(.drain, discard) {
    return .{ .settings = {} };
}
fn discard(_: anytype) void {}

fn Unary(comptime action: Action, comptime f: anytype) type {
    return core.Define(void, Single, .{ .action = action, .handler = f });
}

fn Single(In: type, _: type, comptime spec: anytype) core.Pipe {
    const action = spec.action;
    const name = @tagName(action);
    const stops = action == .takeWhile;
    const Call = di.Bound(spec.handler, &.{In});
    switch (action) {
        .map => if (Call.Output == void) @compileError("map needs a value, use tap or forEach for effects"),
        .filter, .takeWhile => if (Call.Output != bool) @compileError(name ++ " expects a bool predicate"),
        .tap, .forEach, .drain => if (Call.Output != void) @compileError(name ++ " expects a void handler"),
    }
    const Output = switch (action) {
        .map => Call.Output,
        .forEach, .drain => End,
        else => In,
    };
    return core.Pipe.step(name, Output, struct {
        const Next = Step(Output);

        call: Call,
        stopped: if (stops) bool else void = if (stops) false else {},

        pub fn init(self: *@This(), _: void, env: anytype) void {
            self.* = .{ .call = .init(env) };
        }

        pub fn step(self: *@This(), item: In) !Next {
            if (stops and self.stopped) return .{ .flow = .done };
            const result = try self.call.call(.{item});
            switch (action) {
                .map => return Next.emit(result),
                .tap => return Next.emit(item),
                .forEach, .drain => return .{},
                .filter => return if (result) Next.emit(item) else .{},
                .takeWhile => {
                    if (result) return Next.emit(item);
                    self.stopped = true;
                    return .{ .flow = .done };
                },
            }
        }
    });
}

pub fn take(n: usize) core.Define(usize, Prefix, .take) {
    return .{ .settings = n };
}
pub fn skip(n: usize) core.Define(usize, Prefix, .skip) {
    return .{ .settings = n };
}

fn Prefix(In: type, _: type, comptime mode: enum { take, skip }) core.Pipe {
    const name = @tagName(mode);
    return core.Pipe.step(name, In, struct {
        const Next = Step(In);
        left: usize,

        pub fn init(self: *@This(), count: usize, _: anytype) void {
            self.left = count;
        }

        pub fn step(self: *@This(), item: In) !Next {
            if (self.left == 0) return if (mode == .take) .{ .flow = .done } else Next.emit(item);
            self.left -= 1;
            if (mode == .skip) return .{};
            return .{ .output = item, .flow = if (self.left == 0) .done else .more };
        }
    });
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

fn Accumulator(In: type, A: type, comptime spec: anytype) core.Pipe {
    const mode = spec.mode;
    const name = @tagName(mode);
    const Call = di.Bound(spec.handler, &.{ A, In });
    if (Call.Output != A) @compileError(name ++ " expects the reducer to return its state type");
    return core.Pipe.step(name, A, struct {
        const Next = Step(A);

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
            if (mode == .fold) _ = try out.push(self.state);
            try out.finish();
        }
    });
}

pub fn flatten() core.Define(void, Flatten, {}) {
    return .{ .settings = {} };
}

fn Flatten(In: type, _: type, _: void) core.Pipe {
    return core.Pipe.step("flatten", @import("std").meta.Elem(In), struct {
        pub fn push(_: *@This(), items: In, out: anytype) !Flow {
            for (items) |item| if (try out.push(item) == .done) return .done;
            return .more;
        }
    });
}
