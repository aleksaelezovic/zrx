const z = @import("zrx");
const std = @import("std");
const io = std.testing.io;
const equal = std.testing.expectEqual;
const expect = std.testing.expect;
const data = [_]u32{ 1, 2, 3, 4, 5, 6 };
fn add(a: u64, b: u32) u64 {
    return a + b;
}

fn combine(a: u64, b: u64) u64 {
    return a + b;
}

fn plus(x: u32) u32 {
    return x + 10;
}

fn even(x: u32) bool {
    return x % 2 == 0;
}

fn widen(x: u32) u64 {
    return x;
}

const Sum = struct {
    var value: u64 = 0;
    var calls: u32 = 0;
    fn reset() void {
        value = 0;
        calls = 0;
    }
    fn save(x: u64) void {
        value += x;
        calls += 1;
    }
    fn check(x: u64) !void {
        try equal(x, value);
        try equal(1, calls);
    }
};
const deadline: std.Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(3) } };

test "two queued paths rejoin before one shared fold" {
    const b = z.branch(.{ z.worker(1, .{}), z.worker(2, .{}) });
    const p = z.pipe(.{ b, z.fold(5, add), z.forEach(Sum.save) });
    for (0..5) |_| {
        Sum.reset();
        try p.run(z.fromSlice(&data), .{io});
        try Sum.check(47);
    }
}

test "a queued final value rejoins direct items before the shared fold" {
    Sum.reset();
    const b = z.branch(.{ z.worker(2, z.fold(7, add)), z.map(widen) });
    try z.pipe(.{ b, z.fold(0, combine), z.forEach(Sum.save) }).run(z.fromSlice(&data), .{io});
    try Sum.check(49);
}

test "a queued local stop leaves a pending fold and keeps the direct sibling live" {
    Sum.reset();
    const b = z.branch(.{ z.worker(1, .{ z.take(2), z.fold(10, add) }), z.map(widen) });
    try z.pipe(.{ b, z.fold(0, combine), z.forEach(Sum.save) }).run(z.fromSlice(&data), .{io});
    try Sum.check(34);
}

test "direct completion before a queue drains its accepted values" {
    Sum.reset();
    const b = z.branch(.{ .{ z.take(2), z.worker(1, z.map(plus)) }, .{ z.take(1), z.worker(2, .{}) } });
    try z.pipe(.{ b, z.fold(0, add), z.forEach(Sum.save) }).run(z.fromSlice(&data), .{io});
    try Sum.check(24);
}

test "an unmatched queued route emits its seeded fold" {
    Sum.reset();
    const r = z.route(.{ z.when(even, z.worker(1, z.fold(7, add))), z.otherwise(z.worker(1, z.fold(11, add))) });
    try z.pipe(.{ r, z.fold(0, combine), z.forEach(Sum.save) }).run(z.fromSlice(&[_]u32{ 1, 3, 5 }), .{io});
    try Sum.check(27);
}

test "the last output closes a later queue only once" {
    Sum.reset();
    const r = z.route(.{ z.when(even, z.worker(2, z.map(plus))), z.otherwise(.{ z.worker(1, .{}), z.worker(1, .{}) }) });
    try z.pipe(.{ r, z.worker(2, .{ z.fold(0, add), z.forEach(Sum.save) }) }).run(z.fromSlice(&data), .{io});
    try Sum.check(51);
}

test "a shared limit stops a broadcast and suppresses later output" {
    Sum.reset();
    const b = z.branch(.{ z.worker(1, .{}), z.worker(2, .{}) });
    const p = z.pipe(.{ b, z.take(1), z.fold(0, add), z.forEach(Sum.save) });
    try p.run(z.fromSlice(&data), .{io});
    try Sum.check(1);
}

test "a named rejoin preserves heterogeneous outputs from two tasks" {
    Sum.reset();
    const H = struct {
        fn count(a: u32, _: u32) u32 {
            return a + 1;
        }
        fn stat(a: u64, x: anytype) u64 {
            return switch (x) {
                .sum => |s| a + s,
                .count => |n| a + 100 * n,
            };
        }
    };
    const b = z.branch(.{ .sum = z.worker(2, z.fold(0, add)), .count = z.worker(1, z.fold(0, H.count)) });
    try z.pipe(.{ b, z.fold(0, H.stat), z.forEach(Sum.save) }).run(z.fromSlice(&data), .{io});
    try Sum.check(621);
}

test "two worker-local folds and a queue emit all final values into one continuation" {
    Sum.reset();
    const b = z.branch(.{ z.concurrent(2, z.fold(5, add)), z.worker(2, z.fold(3, add)) });
    try z.pipe(.{ b, z.fold(0, combine), z.forEach(Sum.save) }).run(z.fromSlice(&data), .{io});
    try Sum.check(55);
}

test "a parked producer wakes even if every path still owes its final fold" {
    const H = struct {
        pub const Item = u32;
        var left: std.Io.Event = .unset;
        pub fn run(_: @This(), out: anytype) void {
            _ = out.push(3);
            out.wait(deadline) catch @panic("producer still parked");
            left.set(io);
        }
        fn wait(x: u64) u64 {
            left.waitTimeout(io, deadline) catch @panic("fold waited for source");
            return x;
        }
    };
    Sum.reset();
    const path = z.worker(1, .{ z.take(1), z.fold(4, add), z.map(H.wait) });
    const b = z.branch(.{ path, path });
    try z.pipe(.{ b, z.fold(0, combine), z.forEach(Sum.save) }).run(H{}, .{io});
    try Sum.check(14);
}

test "a stopped shared output does not discard earlier inputs accepted by a terminal sibling" {
    const H = struct {
        var complete: std.Io.Event = .unset;
        var local: u64 = 0;
        fn hold(x: u32) u32 {
            if (x == 1) complete.waitTimeout(io, deadline) catch @panic("other path never closed");
            return x;
        }
        fn release(_: u32) void {
            complete.set(io);
        }
        fn save(x: u64) void {
            local = x;
        }
        fn third(x: u32) bool {
            return x == 3;
        }
    };
    const b = z.branch(.{
        z.worker(4, .{ z.map(H.hold), z.fold(0, add), z.forEach(H.save) }),
        z.filter(H.third),
    });
    try z.pipe(.{ b, z.take(1), z.forEach(H.release) }).run(z.fromSlice(&data), .{io});
    try equal(6, H.local);
}

test "a queued route rejoins a queued sibling, then closes the outer fold" {
    Sum.reset();
    const r = z.route(.{ z.when(even, z.worker(1, .{})), z.otherwise(z.worker(2, z.map(plus))) });
    const p = z.pipe(.{ z.branch(.{ r, z.worker(3, .{}) }), z.fold(5, add), z.forEach(Sum.save) });
    try p.run(z.fromSlice(&data), .{io});
    try Sum.check(77);
}

test "a queued route inside a pool tail can forward final folds through another queue" {
    Sum.reset();
    const r = z.route(.{ z.when(even, z.worker(1, z.fold(2, add))), z.otherwise(z.worker(1, z.fold(3, add))) });
    const b = z.branch(.{
        .{ z.concurrent(2, z.map(plus)), r, z.worker(1, .{}) },
        z.worker(2, z.fold(7, add)),
    });
    const p = z.pipe(.{ b, z.fold(10, combine), z.forEach(Sum.save) });
    try p.run(z.fromSlice(&data), .{io});
    try Sum.check(124);
}

test "the outer limit closes a nested asynchronous join exactly once" {
    const inner = z.branch(.{ .{ z.worker(1, .{}), z.worker(1, .{}) }, z.worker(1, .{}) });
    const r = z.route(.{ z.when(even, inner), z.otherwise(z.worker(1, .{})) });
    const p = z.pipe(.{ z.worker(1, .{}), r, z.take(1), z.fold(0, add), z.forEach(Sum.save) });
    const items: [64]u32 = @splat(2);
    Sum.reset();
    try p.run(z.fromSlice(&items), .{io});
    try Sum.check(2);
}

test "a direct path can close before an asynchronous sibling even starts producing" {
    const inner = z.branch(.{ z.worker(1, .{}), z.worker(1, .{}) });
    const outer = z.branch(.{ z.map(plus), inner });
    Sum.reset();
    try z.pipe(.{ outer, z.take(1), z.fold(0, add), z.forEach(Sum.save) }).run(z.fromSlice(&data), .{io});
    try Sum.check(11);
}

test "a shared stop frees a producer blocked on a sibling before its handler returns" {
    const H = struct {
        pub const Item = u32;
        var parked: std.Io.Event = .unset;
        var left: std.Io.Event = .unset;
        var missed: std.atomic.Value(bool) = .init(false);
        pub fn run(_: @This(), out: anytype) void {
            defer left.set(io);
            for (1..100) |n| {
                if (n == 3) parked.set(io);
                if (out.push(@intCast(n)) == .done) return;
            }
        }
        fn waitSource(x: u32) u32 {
            left.waitTimeout(io, deadline) catch {
                missed.store(true, .release);
            };
            return x;
        }
        fn afterFill(x: u32) u32 {
            parked.waitTimeout(io, deadline) catch {
                missed.store(true, .release);
            };
            return x;
        }
    };
    const b = z.branch(.{ z.worker(1, z.map(H.waitSource)), z.worker(3, z.map(H.afterFill)) });
    Sum.reset();
    try z.pipe(.{ b, z.take(1), z.fold(0, add), z.forEach(Sum.save) }).run(H{}, .{io});
    try expect(!H.missed.load(.acquire));
    try Sum.check(1);
}

test "a nonterminal tagged group can be nested under an asynchronous route" {
    const H = struct {
        fn toU32(tag: anytype) u32 {
            return switch (tag) {
                .original => |x| x,
                .higher => |x| x * 2,
            };
        }
    };
    const b = z.branch(.{ .original = z.worker(2, .{}), .higher = z.worker(1, z.map(plus)) });
    const r = z.route(.{ z.when(even, .{ b, z.map(H.toU32) }), z.otherwise(z.worker(1, .{})) });
    Sum.reset();
    try z.pipe(.{ r, z.fold(0, add), z.forEach(Sum.save) }).run(z.fromSlice(&data), .{io});
    try Sum.check(105);
}

test "partial startup of nested rejoining paths leaves no source or final value" {
    var backend: std.Io.Threaded = .init(std.testing.allocator, .{ .concurrent_limit = .limited(2) });
    defer backend.deinit();
    const Source = struct {
        pub const Item = u32;
        var started = false;

        pub fn run(_: @This(), _: anytype) void {
            started = true;
        }
    };
    Sum.reset();
    const child = z.branch(.{ z.worker(1, .{}), z.worker(1, .{}) });
    const p = z.pipe(.{ z.branch(.{ child, z.worker(1, .{}) }), z.fold(9, add), z.forEach(Sum.save) });
    try std.testing.expectError(error.ConcurrencyUnavailable, p.run(Source{}, .{backend.io()}));
    try expect(!Source.started);
    try equal(0, Sum.calls);
}

test "canceling two draining paths joins both without flushing the shared fold" {
    const H = struct {
        var entered: std.Io.Event = .unset;
        var active: std.atomic.Value(usize) = .init(0);
        var left: std.atomic.Value(usize) = .init(0);

        fn hold(x: u32) u32 {
            if (active.fetchAdd(1, .acq_rel) == 1) entered.set(io);
            defer _ = left.fetchAdd(1, .acq_rel);
            io.sleep(.fromSeconds(3), .awake) catch {};
            return x;
        }

        fn drive() anyerror!void {
            const path = z.worker(2, z.map(hold));
            const p = z.pipe(.{ z.branch(.{ path, path }), z.fold(0, add), z.forEach(Sum.save) });
            try p.run(z.fromSlice(data[0..1]), .{io});
        }
    };
    Sum.reset();
    var pending = try io.concurrent(H.drive, .{});
    defer _ = pending.cancel(io) catch {};
    try H.entered.waitTimeout(io, deadline);
    try std.testing.expectError(error.Canceled, pending.cancel(io));
    try equal(2, H.left.load(.acquire));
    try equal(0, Sum.calls);
}
