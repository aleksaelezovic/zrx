//! The contracts an operator and a source of a caller's own are written
//! against, with nothing but the public module.
const std = @import("std");
const z = @import("zrx");
const support = @import("support.zig");
const Log = support.Log;
const store = support.store;
const add = support.add;
const even = support.even;

/// A step returns the item to emit, or skips it.
fn every(comptime n: usize) z.Pipe {
    return .step(.{ .state = @as(usize, 0), .step = struct {
        fn step(seen: *usize, input: anytype, _: anytype) ?@TypeOf(input) {
            seen.* += 1;
            return if (seen.* % n == 0) input else null;
        }
    }.step });
}

/// If the stream ends on an odd item, pair that item with itself.
const pairwise: z.Pipe = .init(.{ .state = @as(?u32, null), .push = struct {
    fn push(held: *?u32, input: z.Step(u32), env: anytype, out: anytype) void {
        if (input == .item) {
            if (held.*) |first| {
                held.* = null;
                return out.push(.{ .item = env.call(scaledSum, .{ first, input.item }) });
            }
            held.* = input.item;
            return;
        }
        if (held.*) |last| out.push(.{ .item = env.call(scaledSum, .{ last, last }) });
        if (!out.stopped()) out.push(.end);
    }
}.push });

const Scale = struct { by: u32 };
fn scaledSum(scale: Scale, a: u32, b: u32) u32 {
    return (a + b) * scale.by;
}

/// Counts up from `first` until nobody wants more.
const Counter = struct {
    pub const Item = u32;
    first: u32,

    pub fn run(self: *const Counter, ctx: anytype) !void {
        var next = self.first;
        while (!ctx.stopped()) : (next += 1) ctx.push(.{ .item = next });
    }
};

test "an operator of a caller's own is a pipe like any other" {
    var log: Log = .{};
    const p = z.pipe(.{ every(2), pairwise, z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4, 5, 6 }), .{ &log, Scale{ .by = 10 } });
    try log.expect(&.{ 60, 120 });
}

test "it composes with the others, in a branch" {
    var log: Log = .{};
    const p = z.pipe(.{
        z.branch(.{
            .{ every(3), pairwise },
            .{ z.filter(even), every(2) },
        }),
        z.fold(@as(u32, 0), add),
        z.forEach(store),
    });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4, 5, 6 }), .{ &log, Scale{ .by = 1 } });
    try log.expect(&.{9 + 4});
}

test "a source of a caller's own runs until it is answered done" {
    var log: Log = .{};
    try z.pipe(.{ z.take(3), z.forEach(store) }).run(Counter{ .first = 5 }, .{&log});
    try log.expect(&.{ 5, 6, 7 });
}

test "a producer receives its dependencies as leading parameters" {
    const H = struct {
        fn produce(value: u32, scale: Scale, out: anytype) !void {
            out.push(.{ .item = value * scale.by });
        }
    };
    var log: Log = .{};
    try z.forEach(store).run(z.fromProducer(u32, H.produce), .{ &log, Scale{ .by = 2 }, @as(u32, 3) });
    try log.expect(&.{6});
}

test "all operators and compositions are the same concrete type" {
    const pipes = [_]z.Pipe{
        z.map(support.pass),
        z.filter(even),
        z.tap(store),
        z.takeWhile(even),
        z.take(2),
        z.skip(1),
        z.scan(0, add),
        z.fold(0, add),
        z.flatten(),
        z.forEach(store),
        z.drain(),
        z.pipe(.{z.map(support.pass)}),
        z.branch(.{ z.take(1), z.take(2) }),
        z.route(.{ z.when(even, z.take(1)), z.otherwise(z.skip(1)) }),
        pairwise,
        every(2),
    };
    inline for (pipes) |p| {
        const named = p.withMetadata("purpose", "audit");
        try std.testing.expect(@TypeOf(p) == z.Pipe);
        try std.testing.expect(@TypeOf(named) == z.Pipe);
        inline for (.{ "init", "step", "push", "withMetadata", "run" }) |method| {
            try std.testing.expect(@hasDecl(@TypeOf(named), method));
        }
        inline for (.{ "bind", "start", "Bound", "Output", "Operator" }) |method| {
            try std.testing.expect(!@hasDecl(@TypeOf(named), method));
        }
        try std.testing.expect(p.metadata.get("purpose") == null);
        try std.testing.expectEqualStrings("audit", named.metadata.get("purpose"));
    }
}

test "a step infers a new output type from an injected handler" {
    const H = struct {
        fn scale(factor: Scale, item: anytype) u32 {
            return item * factor.by;
        }

        fn step(_: *void, input: anytype, env: anytype) ?@TypeOf(env.call(scale, .{input})) {
            comptime std.debug.assert(!@hasDecl(@TypeOf(env.*), "push"));
            return env.call(scale, .{input});
        }
    };
    const op: z.Pipe = .step(.{ .step = H.step });
    const scaled = op.withMetadata("name", "scaled");
    const p = z.pipe(.{ scaled, z.forEach(store) });
    var log: Log = .{};
    try p.run(z.fromSlice(&[_]u8{ 1, 2 }), .{ Scale{ .by = 1000 }, &log });
    try log.expect(&.{ 1000, 2000 });
}

test "metadata is typed, persistent, and separate from execution" {
    const original = z.take(2).withMetadata("limit", 2).withMetadata("purpose", "log");
    const changed = original
        .withMetadata("purpose", .{ .level = 3 })
        .withMetadata("limit", 0);
    try std.testing.expectEqualStrings("take", original.metadata.get("name"));
    try std.testing.expectEqualStrings("log", original.metadata.get("purpose"));
    try std.testing.expectEqual(2, original.metadata.get("limit"));
    try std.testing.expectEqual(3, changed.metadata.get("purpose").level);
    try std.testing.expectEqual(0, changed.metadata.get("limit"));
    var log: Log = .{};
    try z.pipe(.{ changed, z.forEach(store) }).run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{&log});
    try log.expect(&.{ 1, 2 });
}

test "a single-child pipe keeps its metadata separate" {
    const child = z.take(2).withMetadata("purpose", "sampling");
    const parent = z.pipe(.{child});
    try std.testing.expectEqualStrings("pipe", parent.metadata.get("name"));
    try std.testing.expect(parent.metadata.get("purpose") == null);
    try std.testing.expectEqualStrings("sampling", child.metadata.get("purpose"));
}

test "metadata preserves the configured count and seed" {
    const items = z.fromSlice(&[_]u32{ 1, 2, 3, 4 });
    inline for ([_]usize{ 1, 2, 3 }) |n| {
        const first = z.take(n).withMetadata("limit", "user");
        const seed: u32 = @intCast(n + 5);
        const total = z.pipe(.{ first, z.fold(seed, add), z.forEach(store) })
            .withMetadata("name", "sum")
            .withMetadata("name", "total");
        try std.testing.expectEqualStrings("total", total.metadata.get("name"));
        try std.testing.expectEqualStrings("user", first.metadata.get("limit"));
        var log: Log = .{};
        try total.run(items, .{&log});
        try log.expect(&.{seed + @as(u32, @intCast(n * (n + 1) / 2))});
    }
}

test "a custom step reads a runtime setting from each run" {
    const items = z.fromSlice(&[_]u32{ 1, 2, 3, 4 });
    const byN: z.Pipe = .step(.{ .state = @as(usize, 0), .step = struct {
        fn step(n: usize, seen: *usize, item: u32, _: anytype) ?u32 {
            seen.* += 1;
            return if (seen.* % n == 0) item else null;
        }
    }.step });
    const p = z.pipe(.{ every(2), byN, z.forEach(store) });
    for ([_]usize{ 1, 2 }) |n| {
        var log: Log = .{};
        try p.run(items, .{ &log, n });
        try log.expect(if (n == 1) &.{ 2, 4 } else &.{4});
    }
}

test "an injected sink sees the same read-only environment on items and automatic completion" {
    const sink: z.Pipe = .init(.{ .output = void, .push = struct {
        fn push(log: *Log, _: *void, input: z.Step(u32), env: anytype, _: void) void {
            comptime std.debug.assert(@TypeOf(env) == *const @TypeOf(env.*));
            store(log, if (input == .item) input.item else 0);
        }
    }.push });
    const src = z.fromSlice(&[_]u32{1});
    inline for (.{ sink, z.branch(.{sink}) }) |p| {
        var log: Log = .{};
        try p.run(src, .{&log});
        try log.expect(&.{ 1, 0 });
    }
    inline for (.{
        z.pipe(.{ z.queue(1), sink }),
        z.branch(.{.{ z.queue(1), sink }}),
        z.concurrent(1, sink),
    }) |p| {
        var log: Log = .{};
        try p.run(src, .{ std.testing.io, &log });
        try log.expect(&.{ 1, 0 });
    }
}

test "skip respects effects and ignores operator names" {
    var log: Log = .{};
    const p = z.pipe(.{
        z.skip(1).withMetadata("name", "custom"),
        z.skip(1),
        z.tap(store).withMetadata("name", "skip"),
        z.skip(1),
        z.forEach(store),
    });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4 }), .{&log});
    try log.expect(&.{ 3, 4, 4 });
}

test "comptime settings and metadata survive routing and a join" {
    const items = z.fromSlice(&[_]u32{ 1, 2, 3, 4 });
    inline for ([_]usize{ 1, 2, 3, 4 }, [_]u32{ 4, 13, 16, 20 }) |n, expected| {
        const limited = z.route(.{
            z.when(even, z.take(n).withMetadata("group", .even)),
            z.otherwise(.{ z.take(n), z.map(support.pass) }),
        })
            .withMetadata("name", "limited by parity");
        const total = z.pipe(.{
            z.branch(.{ limited, z.take(n) }),
            z.fold(0, add),
            z.forEach(store),
        })
            .withMetadata("purpose", "sum");
        var log: Log = .{};
        try total.run(items, .{&log});
        try log.expect(&.{expected});
    }
}

test "one in-place resource and fresh local counters for every occurrence, even on empty input" {
    const State = struct { address: *@This() };
    const Probe = struct {
        pub const state = z.resource(State, acquire, release);

        fn acquire(calls: *support.Count, self: *State) void {
            support.count(calls, 0);
            self.* = .{ .address = self };
        }

        fn release(calls: *support.Count, self: *State) void {
            std.debug.assert(self.address == self);
            support.count(calls, 0);
        }

        fn push(resource: State, seen: *u32, input: z.Step(u32), _: anytype, out: anytype) void {
            std.debug.assert(resource.address.address == resource.address);
            if (input == .item) {
                seen.* += 1;
                std.debug.assert(seen.* == input.item);
            }
            out.push(input);
        }
    };
    const probe: z.Pipe = .init(.{ .state = @as(u32, 0), .push = Probe.push });
    const p = z.pipe(.{ probe, z.branch(.{ probe, .{ probe, probe } }), z.drain() });
    const items = [_]u32{ 1, 2, 3, 4 };
    for ([_][]const u32{ items[0..0], &items }) |input| {
        var calls: support.Count = .{};
        try p.run(z.fromSlice(input), .{ &calls, Probe.state });
        try std.testing.expectEqual(2, calls.get());
    }
}

test "failed acquisition stops setup before the source starts" {
    const H = struct {
        fn acquire() !u8 {
            return error.SetupFailed;
        }
        fn push(_: *u8, _: z.Step(u32), _: anytype, _: anytype) void {
            unreachable;
        }
    };
    const reject: z.Pipe = .init(.{ .state = u8, .output = void, .push = H.push });
    var seen: support.Count = .{};
    const p = z.pipe(.{ z.tap(support.count), reject });
    try std.testing.expectError(error.SetupFailed, p.run(z.fromSlice(&[_]u32{1}), .{ &seen, z.resource(u8, H.acquire, null) }));
    try std.testing.expectEqual(0, seen.get());
}

test "a custom pipe can stop on an item it chooses to emit or discard" {
    const Select = struct {
        fn stopped(done: *const bool) bool {
            return done.*;
        }
        fn push(done: *bool, input: z.Step(u32), ctx: anytype, out: anytype) void {
            if (input == .end) return out.push(.end);
            const item = input.item;
            ctx.call(support.count, .{item});
            if (item == 0) return;
            if (item <= 2) out.push(.{ .item = item * 10 });
            if (item >= 2) {
                done.* = true;
                if (!out.stopped()) out.push(.end);
            }
        }
    };
    const op: z.Pipe = .init(.{ .state = false, .push = Select.push, .stopped = Select.stopped });
    const select = op.withMetadata("name", "select");
    try std.testing.expectEqualStrings("select", select.metadata.get("name"));
    const p = z.pipe(.{ select, z.forEach(store) });
    for ([_]u32{ 2, 3 }) |last| {
        var log: Log = .{};
        var calls: support.Count = .{};
        try p.run(z.fromSlice(&[_]u32{ 0, 1, last, 1 }), .{ &log, &calls });
        try log.expect(if (last == 2) &.{ 10, 20 } else &.{10});
        try std.testing.expectEqual(3, calls.get());
    }
}

test "a null item is emitted and a skipped item is absent" {
    const Maybe = struct {
        fn optional(item: u32) ?u32 {
            return if (item == 0) null else item;
        }

        fn keep(item: ?u32) bool {
            return item != 1;
        }

        fn value(item: ?u32) u32 {
            return item orelse 42;
        }
    };
    var log: Log = .{};
    const p = z.pipe(.{ z.map(Maybe.optional), z.filter(Maybe.keep), z.map(Maybe.value), z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 0, 1, 2 }), .{&log});
    try log.expect(&.{ 42, 2 });
}

test "generic steps and route predicates share typed dependencies across runs" {
    const Handlers = struct {
        fn matches(scale: Scale, item: anytype) bool {
            return item < scale.by;
        }

        fn scaleTwice(a: Scale, b: Scale, item: anytype) u32 {
            return item * a.by * b.by;
        }
    };
    const transform = z.map(Handlers.scaleTwice);
    try std.testing.expect(@TypeOf(transform) == z.Pipe);
    const p = z.pipe(.{
        z.route(.{z.when(Handlers.matches, transform)}),
        z.fold(0, add),
        z.forEach(store),
    });
    var log: Log = .{};
    try p.run(z.fromSlice(&[_]u8{ 1, 2, 3 }), .{ Scale{ .by = 2 }, &log });
    try p.run(z.fromSlice(&[_]u16{ 2, 3, 4 }), .{ &log, Scale{ .by = 4 } });
    try log.expect(&.{ 4, 80 });
}

test "a shared seed initializes independent pipes and releases after the source" {
    const Input = struct {
        pub const Item = u32;
        first: u32,

        fn scale(log: *Log) Scale {
            store(log, 1);
            return .{ .by = 10 };
        }

        fn closeScale(log: *Log, _: *Scale) void {
            store(log, 9);
        }

        fn seed(log: *Log, factor: Scale) !u32 {
            store(log, 2);
            return factor.by;
        }

        fn closeSeed(log: *Log, _: *u32) void {
            store(log, 8);
        }

        fn open(log: *Log, start: u32) @This() {
            store(log, 3);
            return .{ .first = start };
        }

        fn close(log: *Log, self: *@This()) void {
            store(log, self.first);
        }

        pub fn run(first: u32, self: *@This(), ctx: anytype) !void {
            self.first = 7;
            ctx.push(.{ .item = first });
        }
    };
    const scale = z.resource(Scale, Input.scale, Input.closeScale);
    const seed = z.resource(u32, Input.seed, Input.closeSeed);
    const src = z.resource(Input, Input.open, Input.close);
    const p = z.pipe(.{ z.scan(u32, add), z.take(1), z.fold(u32, add), z.forEach(store) });
    for (0..2) |_| {
        var log: Log = .{};
        try p.run(src, .{ seed, scale, &log });
        try log.expect(&.{ 1, 2, 3, 30, 7, 8, 9 });
    }
}

test "a named seed and a scalar with the same underlying type use different bindings" {
    const Seed = struct {
        value: u32,
        fn plus(s: @This(), item: u32) @This() {
            return .{ .value = s.value + item };
        }
        fn valueOf(s: @This()) u32 {
            return s.value;
        }
    };
    const p = z.pipe(.{ z.fold(Seed, Seed.plus), z.map(Seed.valueOf), z.fold(u32, add), z.forEach(store) });
    var log: Log = .{};
    try p.run(z.fromSlice(&[_]u32{1}), .{ Seed{ .value = 10 }, @as(u32, 100), &log });
    try log.expect(&.{111});
}

test "failed setup unwinds only acquired dependencies" {
    const H = struct {
        fn start(log: *Log) u32 {
            store(log, 1);
            return 1;
        }

        fn end(log: *Log, _: *u32) void {
            store(log, 9);
        }

        fn open(log: *Log, first: u32) !Counter {
            if (first == 0) return error.OpenFailed;
            store(log, 2);
            return .{ .first = first };
        }

        fn close(log: *Log, _: *Counter) void {
            store(log, 8);
        }

        fn scale(log: *Log, _: u32) Scale {
            store(log, 2);
            return .{ .by = 3 };
        }
        fn release(log: *Log, _: *Scale) void {
            store(log, 8);
        }
        fn fail(_: Scale) !u8 {
            return error.SeedFailed;
        }
        fn reject(_: u32) !Scale {
            return error.BindingFailed;
        }
    };
    const binding = z.resource(u32, H.start, H.end);
    const src = z.resource(Counter, H.open, H.close);
    const child = z.fold(u32, add);
    const p = z.pipe(.{ z.branch(.{ child, child, child }), z.drain() });
    var log: Log = .{};
    try std.testing.expectError(error.BindingFailed, p.run(src, .{ z.resource(Scale, H.reject, null), binding, &log }));
    try log.expect(&.{ 1, 9 });
    log = .{};
    try std.testing.expectError(error.OpenFailed, p.run(src, .{ @as(u32, 0), &log }));
    try log.expect(&.{});
    log = .{};
    try std.testing.expectError(error.SeedFailed, p.run(src, .{ z.resource(u8, H.fail, null), z.resource(Scale, H.scale, H.release), binding, &log }));
    try log.expect(&.{ 1, 2, 8, 9 });
}

test "explicitly typed resources can depend on a later binding and the injected cancellation signal" {
    const H = struct {
        fn scale(stop: *z.Cancellation, n: u32) !Scale {
            try std.testing.expect(!stop.isCanceled());
            return .{ .by = n };
        }

        fn produce(factor: Scale, ctx: anytype) !void {
            try std.testing.expectEqual(7, factor.by);
            ctx.push(.{ .item = factor.by });
        }
    };
    var token: z.Cancellation = .{};
    const factor: z.Resource(Scale) = z.resource(Scale, H.scale, null);
    const deps = .{ factor, @as(u32, 7), &token };
    try z.drain().run(z.fromProducer(u32, H.produce), deps);
}

test "a custom pipe can push into a limit using its bare counter" {
    const Inner = struct {
        fn push(left: *usize, input: z.Step(u32), env: anytype, out: anytype) void {
            const limit = z.take(3);
            limit.push(left, input, env, out);
            if (input == .end) env.get(*bool).* = limit.stopped(left);
        }
    };
    const custom: z.Pipe = .init(.{ .state = @as(usize, 3), .push = Inner.push });
    var log: Log = .{};
    var stopped = false;
    try z.pipe(.{ custom, z.forEach(store) }).run(z.fromSlice(&[_]u32{ 1, 2 }), .{ &log, &stopped });
    try log.expect(&.{ 1, 2 });
    try std.testing.expect(stopped);
}

test "direct pushes accept void state, a void destination and a receiver with just push" {
    const Receiver = struct {
        value: u32 = 0,
        ends: usize = 0,

        pub fn push(self: *@This(), input: z.Step(u32)) void {
            switch (input) {
                .item => |v| self.value += v,
                .end => self.ends += 1,
            }
        }
    };
    const Inner = struct {
        fn step(_: *void, item: u32, _: anytype) ?u32 {
            return if (even(item)) item else null;
        }
        fn push(state: *void, input: z.Step(u32), env: anytype, _: void) void {
            const keep: z.Pipe = .step(.{ .step = step });
            keep.push(state, input, env, env.get(*Receiver));
            z.forEach(store).push(state, input, env, {});
        }
    };
    const custom: z.Pipe = .init(.{ .output = void, .push = Inner.push });
    var log: Log = .{};
    var receiver: Receiver = .{};
    try custom.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4 }), .{ &log, &receiver });
    try log.expect(&.{ 1, 2, 3, 4 });
    try std.testing.expectEqual(6, receiver.value);
    try std.testing.expectEqual(1, receiver.ends);
}

test "a direct drain needs neither dependencies nor a receiver" {
    const env = struct {}{};
    var state: void = {};
    z.drain().push(&state, z.Step(u32){ .item = 2 }, &env, {});
    z.drain().push(&state, @as(z.Step(u32), .end), &env, {});
}

test "adjacent custom pipes can inline their run functions" {
    const Pass = struct {
        pub const parallel = false;

        pub fn Output(In: type, _: type) type {
            return In;
        }

        pub inline fn run(env: anytype, up: anytype, down: anytype) !void {
            return up.run(env, down);
        }
    };
    const pass = z.Pipe.init(Pass);
    const pair = z.pipe(.{ pass, pass });
    var log: Log = .{};
    try z.pipe(.{ pair, pair, z.forEach(store) }).run(z.fromSlice(&[_]u32{3}), .{&log});
    try log.expect(&.{3});
}

test "a dependency used only at release outlives the resource that needs it" {
    const H = struct {
        fn open() u32 {
            return 7;
        }

        fn close(log: *Log, scale: Scale, value: *u32) void {
            store(log, value.* * scale.by);
        }

        fn openScale() Scale {
            return .{ .by = 3 };
        }

        fn closeScale(log: *Log, scale: *Scale) void {
            store(log, scale.by);
        }
    };
    const value = z.resource(u32, H.open, H.close);
    const scale = z.resource(Scale, H.openScale, H.closeScale);
    var log: Log = .{};
    try z.drain().run(z.fromSlice(&[_]u32{}), .{ value, scale, &log });
    try log.expect(&.{ 21, 3 });
}
