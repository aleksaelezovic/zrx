const std = @import("std");
const z = @import("zrx");
const equal = std.testing.expectEqual;
const slice = std.testing.expectEqualSlices;

fn even(x: u32) bool {
    return x % 2 == 0;
}

fn triple(x: u32) u32 {
    return x * 3;
}

fn plus(x: u32) u32 {
    return x + 100;
}

fn sum(a: u32, b: u32) u32 {
    return a + b;
}

const Log = struct {
    var n: usize = 0;
    var items: [32]u32 = undefined;

    fn reset() void {
        n = 0;
    }

    fn save(x: u32) void {
        items[n] = x;
        n += 1;
    }

    fn check(want: []const u32) !void {
        try slice(u32, want, items[0..n]);
    }
};

test "the first match wins and unmatched items are dropped" {
    const H = struct {
        fn small(x: u32) bool {
            return x < 3;
        }
    };
    Log.reset();
    const r = z.route(.{ z.when(even, .{z.map(triple)}), z.when(H.small, z.map(plus)) });
    try z.pipe(.{ r, z.forEach(Log.save) }).run(z.fromSlice(&[_]u32{ 1, 2, 3, 4 }), .{});
    try Log.check(&.{ 101, 6, 12 });
}

test "a stopped case keeps its matches" {
    Log.reset();
    const r = z.route(.{ z.when(even, z.take(1)), z.otherwise(.{z.map(plus)}) });
    try z.pipe(.{ r, z.forEach(Log.save) }).run(z.fromSlice(&[_]u32{ 2, 4, 1, 6, 3 }), .{});
    try Log.check(&.{ 2, 101, 103 });
}

test "once no path wants input a raw instance calls no more predicates" {
    const H = struct {
        var calls: usize = 0;
        fn check(x: u32) bool {
            calls += 1;
            return even(x);
        }

        pub fn push(_: @This(), x: u32) !z.Flow {
            Log.save(x);
            return .more;
        }
    };
    Log.reset();
    const r = z.route(.{ z.when(H.check, z.take(1)), z.otherwise(z.take(1)) });
    var instance: r.Instance(u32, @TypeOf(z.empty_di), H) = try .init(&z.empty_di, .{});
    try equal(.more, try instance.push(2));
    try equal(.more, try instance.push(4));
    try equal(.done, try instance.push(1));
    try equal(.done, try instance.push(3));
    try instance.deinit();
    try equal(3, H.calls);
    try Log.check(&.{ 2, 1 });
}

test "a stopped case waits for close while other cases emit" {
    Log.reset();
    const r = z.route(.{
        z.when(even, .{ z.take(1), z.fold(0, sum) }),
        z.otherwise(z.map(plus)),
    });
    var root: z.pipe(.{ r, z.forEach(Log.save) }).Instance(u32, @TypeOf(z.empty_di), z.End) = try .init(&z.empty_di, .{});
    try equal(.more, try root.push(2));
    try equal(.more, try root.push(4));
    try equal(.more, try root.push(1));
    try Log.check(&.{101});
    try root.deinit();
    try Log.check(&.{ 101, 2 });
    Log.reset();
    try z.pipe(.{ r, z.take(1), z.forEach(Log.save) }).run(z.fromSlice(&[_]u32{ 2, 4, 1 }), .{});
    try Log.check(&.{101});
}

test "reused paths stop independently and flush in case order" {
    Log.reset();
    const path = z.pipe(.{ z.take(2), z.fold(0, sum) });
    const r = z.route(.{ z.when(even, path), z.otherwise(path) });
    var root: z.pipe(.{ r, z.forEach(Log.save) }).Instance(u32, @TypeOf(z.empty_di), z.End) = try .init(&z.empty_di, .{});

    try equal(.more, try root.push(1));
    try equal(.more, try root.push(3));
    try equal(.more, try root.push(2));
    try equal(.done, try root.push(4));
    try equal(0, Log.n);
    try root.deinit();
    try Log.check(&.{ 6, 4 });
}

test "an unmatched path still flushes its seed in case order" {
    Log.reset();
    const r = z.route(.{ z.when(even, z.fold(7, sum)), z.otherwise(z.fold(11, sum)) });
    const p = z.pipe(.{ r, z.forEach(Log.save) });
    try p.run(z.fromSlice(&[_]u32{ 1, 3 }), .{});
    try p.run(z.fromSlice(&[_]u32{}), .{});
    try Log.check(&.{ 7, 15, 7, 11 });
}

test "terminal cases flush once in order after both stop" {
    Log.reset();
    const r = z.route(.{
        z.when(even, .{ z.take(1), z.fold(7, sum), z.forEach(Log.save) }),
        z.otherwise(.{ z.take(1), z.fold(11, sum), z.forEach(Log.save) }),
    });
    var root: r.Instance(u32, @TypeOf(z.empty_di), z.End) = try .init(&z.empty_di, .{});
    try equal(.more, try root.push(1));
    try equal(.more, try root.push(3));
    try equal(.done, try root.push(2));
    try equal(.done, try root.push(4));
    try equal(0, Log.n);
    try root.deinit();
    try Log.check(&.{ 9, 12 });
}

test "a shared stop suppresses later emitters but a nested sink still flushes" {
    const H = struct {
        fn fail(_: u32) u32 {
            @panic("this emitter lost its receiver");
        }
    };
    Log.reset();
    const b = z.branch(.{
        .{ z.fold(20, sum), z.forEach(Log.save) },
        .{ z.fold(30, sum), z.map(H.fail) },
    });
    const r = z.route(.{ z.when(even, z.fold(10, sum)), z.otherwise(b) });
    try z.pipe(.{ r, z.take(1), z.forEach(Log.save) }).run(z.fromSlice(&[_]u32{ 1, 2, 3, 4 }), .{});
    try Log.check(&.{ 16, 24 });
}

test "a route can mix sinks with emitting paths" {
    Log.reset();
    const r = z.route(.{ z.when(even, z.forEach(Log.save)), z.otherwise(z.map(plus)) });
    try z.pipe(.{ r, z.forEach(Log.save) }).run(z.fromSlice(&[_]u32{ 1, 2, 3, 4 }), .{});
    try Log.check(&.{ 101, 2, 103, 4 });
}

test "an error item can be routed into typed handlers" {
    const H = struct {
        const Item = error{Odd}!u32;
        fn parse(x: u32) Item {
            return if (even(x)) x else error.Odd;
        }

        fn failed(x: Item) bool {
            _ = x catch return true;
            return false;
        }

        fn recover(x: Item) u32 {
            return x catch 999;
        }

        fn value(x: Item) u32 {
            return x catch unreachable;
        }
    };
    Log.reset();
    const r = z.route(.{ z.when(H.failed, z.map(H.recover)), z.otherwise(z.map(H.value)) });
    try z.pipe(.{ z.map(H.parse), r, z.forEach(Log.save) }).run(z.fromSlice(&[_]u32{ 1, 2, 3, 4 }), .{});
    try Log.check(&.{ 999, 2, 999, 4 });
}

test "a branch inside a route inside a named branch" {
    const H = struct {
        fn save(x: anytype) void {
            switch (x) {
                .case => |v| Log.save(v),
                .all => |v| Log.save(v + 1000),
            }
        }
    };
    Log.reset();
    const r = z.route(.{z.when(even, z.branch(.{ z.map(triple), z.map(plus) }))});
    const b = z.branch(.{ .case = r, .all = z.take(2) });
    try z.pipe(.{ b, z.forEach(H.save) }).run(z.fromSlice(&[_]u32{ 1, 2, 3, 4 }), .{});
    try Log.check(&.{ 1001, 6, 102, 1002, 12, 104 });
}

test "a dropped item does not fall through after a matching predicate" {
    const H = struct {
        fn fail(_: u32) bool {
            @panic("an earlier predicate matched");
        }

        fn none(_: u32) bool {
            return false;
        }
    };
    Log.reset();
    const r = z.route(.{ z.when(even, z.filter(H.none)), z.when(H.fail, z.map(plus)) });
    try z.pipe(.{ r, z.forEach(Log.save) }).run(z.fromSlice(&[_]u32{ 2, 4 }), .{});
    try Log.check(&.{});
}

test "exhaust small inputs against a direct loop for local and shared stops" {
    inline for (.{ false, true }) |routed| {
        inline for (.{ 1, 2, 3 }) |limit| {
            const left = .{ z.take(2), z.fold(10, sum) };
            const right = .{ z.take(2), z.map(plus) };
            const paths = if (routed)
                z.route(.{ z.when(even, left), z.otherwise(right) })
            else
                z.branch(.{ left, right });
            const p = z.pipe(.{ paths, z.take(limit), z.forEach(Log.save) });
            var combinations: usize = 1;
            for (0..6) |length| {
                for (0..combinations) |code| {
                    Log.reset();
                    var root: p.Instance(u32, @TypeOf(z.empty_di), z.End) = try .init(&z.empty_di, .{});
                    var expected: [3]u32 = undefined;
                    var n: usize = 0;
                    var accepted: usize = 0;
                    var total: u32 = 10;
                    var digits = code;
                    var done = false;
                    for (0..length) |_| {
                        const x = ([_]u32{ 1, 2, 4 })[digits % 3];
                        digits /= 3;
                        if (!done) {
                            if ((!routed or even(x)) and accepted < 2) {
                                total += x;
                                accepted += 1;
                            }
                            if ((!routed or !even(x)) and n < 2) {
                                expected[n] = x + 100;
                                n += 1;
                            }
                            done = n == limit or (accepted == 2 and n == 2);
                        }
                        try equal(if (done) z.Flow.done else z.Flow.more, try root.push(x));
                    }
                    try Log.check(expected[0..n]);
                    if (n < limit) {
                        expected[n] = total;
                        n += 1;
                    }
                    try root.deinit();
                    try Log.check(expected[0..n]);
                }
                combinations *= 3;
            }
        }
    }
}
