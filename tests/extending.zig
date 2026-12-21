//! The contracts an operator and a source of a caller's own are written
//! against, with nothing but the public module.
const std = @import("std");
const z = @import("zrx");
const support = @import("support.zig");
const Log = support.Log;
const store = support.store;
const add = support.add;
const even = support.even;

/// A custom step can be just a value and a push function.
const Period = struct { n: usize, seen: usize = 0 };
fn every(n: usize) @TypeOf(z.step("every", Period{ .n = n }, .{ .push = everyNth })) {
    return z.step("every", Period{ .n = n }, .{ .push = everyNth });
}

fn everyNth(period: *Period, item: anytype, down: anytype) !z.Flow {
    period.seen += 1;
    if (period.seen % period.n != 0) return .more;
    return down.push(item);
}

/// This step needs the input type for its held item and a bound handler.
/// If it ends on an odd item, it pairs that item with itself.
const pairwise = z.step("pairwise", {}, .{
    .bind = Pair,
    .push = pair,
    .finish = lastPair,
});

fn Pair(In: type, _: type) type {
    const Call = z.Bound(scaledSum, &.{ In, In });
    return struct {
        pub const Output = Call.Output;
        call: Call,
        held: ?In = null,
        pub fn init(_: void, env: anytype) @This() {
            return .{ .call = .init(env) };
        }
    };
}

fn pair(s: anytype, item: anytype, down: anytype) !z.Flow {
    const first = s.held orelse {
        s.held = item;
        return .more;
    };
    s.held = null;
    return down.push(try s.call.call(.{ first, item }));
}

fn lastPair(s: anytype, down: anytype) !void {
    if (s.held) |last| _ = try down.push(try s.call.call(.{ last, last }));
}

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
const late = z.step("late", @as(u32, 3), .{ .bind = Late, .push = forward, .finish = pushLast });

fn Late(In: type, _: type) type {
    return struct {
        last: In,
        call: z.Bound(note, &.{z.Flow}),
        pub fn init(last: In, env: anytype) @This() {
            return .{ .last = last, .call = .init(env) };
        }
    };
}
fn forward(_: anytype, item: anytype, down: anytype) !z.Flow {
    return down.push(item);
}
fn pushLast(s: anytype, down: anytype) !void {
    try s.call.call(.{try down.push(s.last)});
}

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
        inline for (.{ "bind", "start", "Bound", "Output" }) |method| {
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
        fn State(_: type, Initial: type) type {
            return Initial;
        }
        pub fn init(initial: @This(), env: anytype) @This() {
            const call = z.Bound(support.count, &.{u32}).init(env);
            call.call(.{0}) catch unreachable;
            return initial;
        }
    };
    const probe = z.step("probe", Probe{}, .{ .bind = Probe.State, .push = forward });
    const p = z.pipe(.{ probe, z.branch(.{ z.queue(1, probe), z.concurrent(2, probe) }), z.drain() });
    const items = [_]u32{ 1, 2, 3, 4 };
    for ([_][]const u32{ items[0..0], &items }) |input| {
        var calls: support.Count = .{};
        try p.run(z.fromSlice(input), .{ std.testing.io, &calls });
        try std.testing.expectEqual(4, calls.get());
    }
}
