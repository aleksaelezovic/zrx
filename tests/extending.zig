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
    return .step(@as(usize, 0), struct {
        fn step(seen: *usize, item: anytype, _: anytype) z.Step(@TypeOf(item)) {
            seen.* += 1;
            return if (seen.* % n == 0) .{ .item = item } else .{};
        }
    }.step);
}

/// This pipe needs the input type for its held item.
/// If it ends on an odd item, it pairs that item with itself.
const pairwise: z.Pipe = .custom(Pair);

const Pair = struct {
    pub fn For(In: type) type {
        return struct {
            pub const Output = u32;
            pub const state: ?In = null;

            pub fn push(held: *?In, item: In, ctx: anytype) !z.Flow {
                const first = held.* orelse {
                    held.* = item;
                    return .more;
                };
                held.* = null;
                return ctx.push(ctx.call(scaledSum, .{ first, item }));
            }

            pub fn finish(held: *?In, ctx: anytype) !void {
                if (held.*) |last| _ = try ctx.push(ctx.call(scaledSum, .{ last, last }));
            }
        };
    }
};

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
        while (try ctx.push(next) == .more) next += 1;
    }
};

/// Passes every item on and, when its input has ended, pushes one more
/// and records the answer.
const late: z.Pipe = .custom(Late);

const Late = struct {
    pub const state: u32 = 3;

    pub fn push(_: *u32, item: u32, ctx: anytype) !z.Flow {
        return ctx.push(item);
    }

    pub fn finish(self: *u32, ctx: anytype) !void {
        ctx.call(note, .{try ctx.push(self.*)});
    }
};

const Answer = struct { flow: ?z.Flow = null };
fn note(answer: *Answer, flow: z.Flow) void {
    answer.flow = flow;
}

fn below5(item: u32) bool {
    return item < 5;
}

test "a pipe that is done answers done to what is pushed after" {
    const one = z.take(1);
    inline for (.{
        z.pipe(.{one}),
        z.pipe(.{z.takeWhile(below5)}),
        z.pipe(.{ z.map(support.pass), one }),
        z.branch(.{ one, one }),
        z.branch(.{ one, .{ z.skip(1), one } }),
        z.pipe(.{ z.branch(.{ z.map(support.pass), z.map(support.pass) }), one }),
        z.route(.{z.otherwise(.{one})}),
        z.route(.{ z.when(even, .{one}), z.otherwise(.{one}) }),
        z.pipe(.{ z.route(.{ z.when(even, .{z.map(support.pass)}), z.otherwise(.{z.map(support.pass)}) }), one }),
    }) |done| {
        var log: Log = .{};
        var answer: Answer = .{};
        const p = z.pipe(.{ late, done, z.forEach(store) });
        try p.run(z.fromSlice(&[_]u32{ 1, 2, 9, 3 }), .{ &log, &answer });
        try std.testing.expectEqual(z.Flow.done, answer.flow.?);
    }
}

test "an operator of a caller's own is a pipe like any other" {
    var log: Log = .{};
    const p = z.pipe(.{ every(2), pairwise, z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4, 5, 6 }), .{ &log, Scale{ .by = 10 } });
    try log.expect(&.{ 60, 120 });
}

test "it composes with the others, in a path and behind a queue" {
    var log: Log = .{};
    const p = z.pipe(.{
        z.branch(.{
            z.queue(2, .{ every(3), pairwise }),
            .{ z.filter(even), every(2) },
        }),
        z.fold(@as(u32, 0), add),
        z.forEach(store),
    });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4, 5, 6 }), .{ &log, Scale{ .by = 1 }, std.testing.io });
    try log.expect(&.{9 + 4});
}

test "a source of a caller's own runs until it is answered done" {
    var log: Log = .{};
    try z.pipe(.{ z.take(3), z.forEach(store) }).run(Counter{ .first = 5 }, .{&log});
    try log.expect(&.{ 5, 6, 7 });
}

test "sources share push and dependency access through merges and queues" {
    const Source = struct {
        pub const Item = u32;
        value: u32,

        pub fn run(self: @This(), ctx: anytype) !void {
            _ = try ctx.push(ctx.call(scaledSum, .{ self.value, ctx.get(u32) }));
        }

        fn produce(value: u32, ctx: anytype) !void {
            _ = try ctx.push(value * ctx.get(Scale).by);
        }
    };
    const one = Source{ .value = 1 };
    const two = z.fromProducer(u32, Source.produce);
    var log: Log = .{};
    const sink = z.forEach(store);
    try sink.run(one, .{ &log, Scale{ .by = 10 }, @as(u32, 2) });
    try log.expect(&.{30});

    log = .{};
    const merged = z.merge(.{ one, two });
    try z.queue(1, sink).run(merged, .{ std.testing.io, @as(u32, 3), Scale{ .by = 2 }, &log });
    try log.expectUnordered(&.{ 8, 6 });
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
        z.queue(2, z.drain()),
        z.concurrent(3, .{z.map(support.pass)}),
        pairwise,
        every(2),
    };
    inline for (pipes) |p| {
        const named = p.withMetadata("purpose", "audit");
        try std.testing.expect(@TypeOf(p) == z.Pipe);
        try std.testing.expect(@TypeOf(named) == z.Pipe);
        inline for (.{ "step", "custom", "withMetadata", "run" }) |method| {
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

        fn step(_: *void, item: anytype, ctx: anytype) z.Step(@TypeOf(ctx.call(scale, .{item}))) {
            return .{ .item = ctx.call(scale, .{item}) };
        }
    };
    const op: z.Pipe = .step({}, H.step);
    const scaled = op.withMetadata("name", "scaled");
    const p = z.pipe(.{ scaled, z.queue(1, z.forEach(store)) });
    var log: Log = .{};
    try p.run(z.fromSlice(&[_]u8{ 1, 2 }), .{ std.testing.io, Scale{ .by = 1000 }, &log });
    try log.expect(&.{ 1000, 2000 });
}

test "metadata is typed, persistent, and separate from execution" {
    const original = z.queue(2, .{z.map(support.pass)}).withMetadata("purpose", "log");
    const changed = original
        .withMetadata("purpose", .{ .level = 3 })
        .withMetadata("capacity", 0);
    try std.testing.expectEqualStrings("queue", original.metadata.get("name"));
    try std.testing.expectEqualStrings("log", original.metadata.get("purpose"));
    try std.testing.expectEqual(2, original.metadata.get("capacity"));
    try std.testing.expectEqual(3, changed.metadata.get("purpose").level);
    try std.testing.expectEqual(0, changed.metadata.get("capacity"));
    var log: Log = .{};
    try z.pipe(.{ changed, z.forEach(store) }).run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{ std.testing.io, &log });
    try log.expect(&.{ 1, 2, 3 });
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
    const byN: z.Pipe = .step(@as(usize, 0), struct {
        fn step(seen: *usize, item: u32, ctx: anytype) z.Step(u32) {
            seen.* += 1;
            return if (seen.* % ctx.get(usize) == 0) .{ .item = item } else .{};
        }
    }.step);
    const p = z.pipe(.{ every(2), byN, z.forEach(store) });
    for ([_]usize{ 1, 2 }) |n| {
        var log: Log = .{};
        try p.run(items, .{ &log, n });
        try log.expect(if (n == 1) &.{ 2, 4 } else &.{4});
    }
}

test "comptime settings and metadata survive routing, workers and a join" {
    const items = z.fromSlice(&[_]u32{ 1, 2, 3, 4 });
    inline for ([_]usize{ 1, 2, 3, 4 }, [_]u32{ 4, 13, 16, 20 }) |n, expected| {
        const limited = z.route(.{
            z.when(even, z.queue(2, z.take(n).withMetadata("group", .even))),
            z.otherwise(.{ z.take(n), z.concurrent(2, z.map(support.pass)) }),
        })
            .withMetadata("name", "limited by parity");
        const total = z.pipe(.{
            z.branch(.{ limited, z.take(n) }),
            z.fold(0, add),
            z.forEach(store),
        })
            .withMetadata("purpose", "sum");
        var log: Log = .{};
        try total.run(items, .{ std.testing.io, &log });
        try log.expect(&.{expected});
    }
}

test "each occurrence and worker initializes once at its final address, even on empty input" {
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

        pub fn push(self: *State, item: u32, ctx: anytype) !z.Flow {
            try std.testing.expect(self.address == self);
            return ctx.push(item);
        }

        pub fn finish(self: *State, _: anytype) !void {
            try std.testing.expect(self.address == self);
        }
    };
    const probe: z.Pipe = .custom(Probe);
    const p = z.pipe(.{ probe, z.branch(.{ z.queue(1, probe), z.concurrent(2, probe) }), z.drain() });
    const items = [_]u32{ 1, 2, 3, 4 };
    for ([_][]const u32{ items[0..0], &items }) |input| {
        var calls: support.Count = .{};
        try p.run(z.fromSlice(input), .{ std.testing.io, &calls });
        try std.testing.expectEqual(8, calls.get());
    }
}

test "failed acquisition stops setup before the source or any worker starts" {
    const reject: z.Pipe = .custom(struct {
        pub const Output = z.End;

        pub const state = z.resource(u8, acquire, null);

        fn acquire() !u8 {
            return error.SetupFailed;
        }

        pub fn push(_: *u8, _: u32, _: anytype) !z.Flow {
            unreachable;
        }
    });
    const src = z.fromSlice(&[_]u32{1});
    var seen: support.Count = .{};
    const record = z.tap(support.count);
    try std.testing.expectError(error.SetupFailed, z.pipe(.{ record, reject }).run(src, .{&seen}));
    const queued = z.pipe(.{ record, z.queue(1, z.map(support.pass)), reject });
    try std.testing.expectError(error.SetupFailed, queued.run(src, .{ std.testing.io, &seen }));
    try std.testing.expectEqual(0, seen.get());
}

test "a step controls emission and stopping independently, including late pushes" {
    const Select = struct {
        fn step(_: *void, item: u32, ctx: anytype) z.Step(u32) {
            ctx.call(support.count, .{item});
            return switch (item) {
                0 => .{},
                1 => .{ .item = 10 },
                2 => .{ .item = 20, .flow = .done },
                else => .{ .flow = .done },
            };
        }
    };
    const op: z.Pipe = .step({}, Select.step);
    const select = op.withMetadata("name", "select");
    try std.testing.expectEqualStrings("select", select.metadata.get("name"));
    const p = z.pipe(.{ late, select, z.forEach(store) });
    for ([_]u32{ 2, 3 }) |last| {
        var log: Log = .{};
        var answer: Answer = .{};
        var calls: support.Count = .{};
        try p.run(z.fromSlice(&[_]u32{ 0, 1, last, 1 }), .{ &log, &calls, &answer });
        try log.expect(if (last == 2) &.{ 10, 20 } else &.{10});
        try std.testing.expectEqual(3, calls.get());
        try std.testing.expectEqual(z.Flow.done, answer.flow.?);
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

test "generic steps and route predicates share typed dependencies across workers and runs" {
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
        z.concurrent(2, z.route(.{z.when(Handlers.matches, transform)})),
        z.fold(0, add),
        z.forEach(store),
    });
    var log: Log = .{};
    try p.run(z.fromSlice(&[_]u8{ 1, 2, 3 }), .{ Scale{ .by = 2 }, std.testing.io, &log });
    try p.run(z.fromSlice(&[_]u16{ 2, 3, 4 }), .{ &log, std.testing.io, Scale{ .by = 4 } });
    try log.expect(&.{ 4, 80 });
}

test "dependency, source and operator resources unwind in reverse order after early stop" {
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

        pub fn run(self: *@This(), ctx: anytype) !void {
            self.first = 7;
            _ = try ctx.push(ctx.get(u32));
        }

        fn initial(log: *Log, start: u32) u32 {
            store(log, 4);
            return start;
        }

        fn release(log: *Log, sum: *u32) void {
            store(log, sum.*);
        }
    };
    const scale = z.resource(Scale, Input.scale, Input.closeScale);
    const seed = z.resource(u32, Input.seed, Input.closeSeed);
    const src = z.resource(Input, Input.open, Input.close);
    const state = z.resource(u32, Input.initial, Input.release);
    const p = z.pipe(.{ z.scan(state, add), z.take(1), z.fold(state, add), z.forEach(store) });
    for (0..2) |_| {
        var log: Log = .{};
        try p.run(src, .{ seed, scale, &log });
        try log.expect(&.{ 1, 2, 3, 4, 4, 30, 30, 20, 7, 8, 9 });
    }
}

test "failed setup unwinds only acquired dependencies, sources and worker states" {
    const H = struct {
        fn start(log: *Log) u32 {
            store(log, 1);
            return 1;
        }

        fn end(log: *Log, _: *u32) void {
            store(log, 9);
        }

        fn open(log: *Log, first: u32) !Counter {
            if (log.len == 2) return error.OpenFailed;
            store(log, 2);
            return .{ .first = first };
        }

        fn close(log: *Log, _: *Counter) void {
            store(log, 8);
        }

        fn worker(log: *Log) !u32 {
            if (log.len == 4) return error.WorkerFailed;
            const id: u32 = @intCast(log.len + 1);
            store(log, id);
            return id;
        }

        fn release(log: *Log, id: *u32) void {
            store(log, id.* + 2);
        }

        fn reject(_: u32) !Scale {
            return error.BindingFailed;
        }
    };
    const binding = z.resource(u32, H.start, H.end);
    const src = z.resource(Counter, H.open, H.close);
    const seed = z.resource(u32, H.worker, H.release);
    const p = z.queue(1, z.concurrent(3, .{ z.fold(seed, add), z.drain() }));
    var log: Log = .{};
    try std.testing.expectError(error.BindingFailed, p.run(src, .{ std.testing.io, z.resource(Scale, H.reject, null), binding, &log }));
    try log.expect(&.{ 1, 9 });
    log = .{};
    try std.testing.expectError(error.OpenFailed, p.run(z.merge(.{ src, src }), .{ std.testing.io, binding, &log }));
    try log.expect(&.{ 1, 2, 8, 9 });
    log = .{};
    try std.testing.expectError(error.WorkerFailed, p.run(src, .{ std.testing.io, binding, &log }));
    try log.expect(&.{ 1, 2, 3, 4, 6, 5, 8, 9 });
}

test "merged sources stay alive until queued results have finished" {
    const H = struct {
        fn open() Counter {
            return .{ .first = 1 };
        }

        fn close(log: *Log, _: *Counter) void {
            store(log, 9);
        }
    };
    const src = z.resource(Counter, H.open, H.close);
    const sources = z.merge(.{ z.merge(.{src}), z.fromSlice(&[_]u32{1}) });
    var log: Log = .{};
    const p = z.queue(1, .{ z.take(1), z.fold(0, add), z.forEach(store) });
    try p.run(sources, .{ std.testing.io, &log });
    try log.expect(&.{ 1, 9 });
}

test "explicitly typed resources can depend on a later binding and the run's stop signal" {
    const H = struct {
        fn scale(stop: z.Stop, n: u32) !Scale {
            try std.testing.expect(!stop.requested());
            return .{ .by = n };
        }

        fn produce(factor: Scale, ctx: anytype) !void {
            try std.testing.expectEqual(7, factor.by);
            _ = try ctx.push(factor.by);
        }
    };
    const deps: struct { z.Resource(Scale), u32 } = .{ z.resource(Scale, H.scale, null), 7 };
    try z.drain().run(z.fromProducer(u32, H.produce), deps);
}
