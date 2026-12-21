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
fn every(n: usize) z.Pipe(Period) {
    return .step(.{ .n = n });
}

const Period = struct {
    n: usize,
    seen: usize = 0,

    pub fn step(self: *Period, item: anytype, _: anytype) !z.Step(@TypeOf(item)) {
        self.seen += 1;
        return if (self.seen % self.n == 0) .{ .item = item } else .{};
    }
};

/// This pipe needs the input type for its held item.
/// If it ends on an odd item, it pairs that item with itself.
const pairwise = z.Pipe(Pair).init(.{});

const Pair = struct {
    pub fn For(In: type) type {
        return struct {
            pub const Output = u32;
            held: ?In = null,

            pub fn init(_: Pair, _: anytype) @This() {
                return .{};
            }

            pub fn push(s: *@This(), item: In, down: anytype) !z.Flow {
                const first = s.held orelse {
                    s.held = item;
                    return .more;
                };
                s.held = null;
                return down.push(try down.call(scaledSum, .{ first, item }));
            }

            pub fn finish(s: *@This(), down: anytype) !void {
                if (s.held) |last| _ = try down.push(try down.call(scaledSum, .{ last, last }));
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

    pub fn run(self: *const Counter, _: anytype, out: anytype) !void {
        var next = self.first;
        while (try out.push(next) == .more) next += 1;
    }
};

/// Passes every item on and, when its input has ended, pushes one more
/// and records the answer.
const late = z.Pipe(Late).init(.{ .last = 3 });

const Late = struct {
    last: u32,

    pub fn push(_: *Late, item: u32, down: anytype) !z.Flow {
        return down.push(item);
    }

    pub fn finish(self: *Late, down: anytype) !void {
        try down.call(note, .{try down.push(self.last)});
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

test "all operators and compositions have the same pipe methods" {
    const pipes = .{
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
        inline for (.{ "push", "finish", "withMetadata", "run" }) |method| {
            try std.testing.expect(@hasDecl(@TypeOf(named), method));
        }
        inline for (.{ "bind", "start", "Bound", "Output", "Operator" }) |method| {
            try std.testing.expect(!@hasDecl(@TypeOf(named), method));
        }
        try std.testing.expect(p.metadata.get("purpose") == null);
        try std.testing.expectEqualStrings("audit", named.metadata.get("purpose"));
    }
}

test "metadata is typed, persistent, and separate from execution" {
    const original = z.queue(2, .{z.map(support.pass)}).withMetadata("purpose", "log");
    const changed = original.withMetadata("purpose", .{ .level = 3 }).withMetadata("capacity", 0);
    try std.testing.expectEqualStrings("queue", original.metadata.get("name"));
    try std.testing.expectEqualStrings("log", original.metadata.get("purpose"));
    try std.testing.expectEqual(2, original.metadata.get("capacity"));
    try std.testing.expectEqual(3, changed.metadata.get("purpose").level);
    try std.testing.expectEqual(0, changed.metadata.get("capacity"));
    var log: Log = .{};
    try z.pipe(.{ changed, z.forEach(store) }).run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{ std.testing.io, &log });
    try log.expect(&.{ 1, 2, 3 });
}

test "metadata leaves only the count and the seed at runtime" {
    const items = z.fromSlice(&[_]u32{ 1, 2, 3, 4 });
    for ([_]usize{ 1, 2, 3 }) |n| {
        const first = z.take(n).withMetadata("limit", "user");
        const seed: u32 = @intCast(n + 5);
        const total = z.pipe(.{ first, z.fold(seed, add), z.forEach(store) })
            .withMetadata("name", "sum")
            .withMetadata("name", "total");
        try std.testing.expectEqualStrings("total", total.metadata.get("name"));
        try std.testing.expectEqualStrings("user", first.metadata.get("limit"));
        try std.testing.expectEqual(@sizeOf(usize), @sizeOf(@TypeOf(first)));
        try std.testing.expectEqual(@sizeOf(struct { usize, u32 }), @sizeOf(@TypeOf(total)));
        var log: Log = .{};
        try total.run(items, .{&log});
        try log.expect(&.{seed + @as(u32, @intCast(n * (n + 1) / 2))});
    }
}

test "a custom step can take a literal or a runtime setting" {
    const items = z.fromSlice(&[_]u32{ 1, 2, 3, 4 });
    const byTwo = every(2);
    for ([_]usize{ 1, 2 }) |n| {
        const byN = every(n).withMetadata("period", "runtime");
        var log: Log = .{};
        try z.pipe(.{ byTwo, byN, z.forEach(store) }).run(items, .{&log});
        try log.expect(if (n == 1) &.{ 2, 4 } else &.{4});
    }
}

test "runtime settings and metadata survive routing, workers and a join" {
    const items = z.fromSlice(&[_]u32{ 1, 2, 3, 4 });
    for ([_]usize{ 1, 2, 3, 4 }, [_]u32{ 4, 13, 16, 20 }) |n, expected| {
        const limited = z.route(.{
            z.when(even, z.queue(2, z.take(n).withMetadata("group", .even))),
            z.otherwise(.{ z.take(n), z.concurrent(2, z.map(support.pass)) }),
        }).withMetadata("name", "limited by parity");
        const total = z.pipe(.{
            z.branch(.{ limited, z.take(n) }),
            z.fold(0, add),
            z.forEach(store),
        }).withMetadata("purpose", "sum");
        var log: Log = .{};
        try total.run(items, .{ std.testing.io, &log });
        try log.expect(&.{expected});
    }
}

test "state is created once per occurrence and worker, even on empty input" {
    const Probe = struct {
        pub fn init(initial: @This(), ctx: anytype) @This() {
            support.count(ctx.get(*support.Count), 0);
            return initial;
        }

        pub fn push(_: *@This(), item: u32, down: anytype) !z.Flow {
            return down.push(item);
        }
    };
    const probe = z.Pipe(Probe).init(.{});
    const p = z.pipe(.{ probe, z.branch(.{ z.queue(1, probe), z.concurrent(2, probe) }), z.drain() });
    const items = [_]u32{ 1, 2, 3, 4 };
    for ([_][]const u32{ items[0..0], &items }) |input| {
        var calls: support.Count = .{};
        try p.run(z.fromSlice(input), .{ std.testing.io, &calls });
        try std.testing.expectEqual(4, calls.get());
    }
}

test "a step controls emission and stopping independently, including late pushes" {
    const Select = struct {
        pub const metadata = .{ .name = "select" };

        pub fn step(_: *@This(), item: u32, ctx: anytype) !z.Step(u32) {
            try ctx.call(support.count, .{item});
            return switch (item) {
                0 => .{},
                1 => .{ .item = 10 },
                2 => .{ .item = 20, .flow = .done },
                else => .{ .flow = .done },
            };
        }
    };
    const select = z.Pipe(Select).step(.{});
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
    try std.testing.expectEqual(0, @sizeOf(@TypeOf(transform)));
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
