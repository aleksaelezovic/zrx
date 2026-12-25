const z = @import("zrx");
const std = @import("std");
const io = std.testing.io;
const equal = std.testing.expectEqual;
const slice = std.testing.expectEqualSlices;
fn add(a: u64, b: u32) u64 {
    return a + b;
}
fn combine(a: u64, b: u64) u64 {
    return a + b;
}
fn double(x: u32) u32 {
    return x * 2;
}
fn even(x: u32) bool {
    return x % 2 == 0;
}
const Sum = struct {
    var total: u64 = 0;
    var calls: usize = 0;
    fn clear() void {
        total = 0;
        calls = 0;
    }
    fn save(x: u64) void {
        total += x;
        calls += 1;
    }
};
const data = [_]u32{ 1, 2, 3, 4, 5, 6 };

test "queues drain in order through a nested sequence" {
    const H = struct {
        var log: [6]u32 = undefined;
        var n: usize = 0;
        fn record(x: u32) void {
            log[n] = x;
            n += 1;
        }
    };
    const p = z.pipe(.{ z.worker(1, z.map(double)), z.worker(2, z.forEach(H.record)) });
    try equal(2, comptime p.Instance(u32).tasks);
    try p.run(z.fromSlice(&data), .{io});
    try slice(u32, &.{ 2, 4, 6, 8, 10, 12 }, H.log[0..H.n]);
}

test "one body per worker and one shared final fold" {
    Sum.clear();
    const p = z.pipe(.{ z.concurrent(3, .{ z.map(double), z.fold(10, add) }), z.fold(100, combine), z.forEach(Sum.save) });
    try p.run(z.fromSlice(&data), .{io});
    try equal(172, Sum.total);
    try equal(1, Sum.calls);
    try p.run(z.fromSlice(&[_]u32{}), .{io});
    try equal(302, Sum.total);
    try equal(2, Sum.calls);
}

const deadline: std.Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(3) } };

test "the capacity counts waiting items, independently of the item being handled" {
    const H = struct {
        pub const Item = u32;
        var filled: std.Io.Event = .unset;
        var fourth: std.Io.Event = .unset;
        var seen: usize = 0;

        pub fn run(_: @This(), out: anytype) void {
            for (1..4) |i| if (out.push(@intCast(i)) == .done) @panic("early stop");
            filled.set(io);
            _ = out.push(4);
            fourth.set(io);
        }
        fn hold(x: u32) void {
            seen += 1;
            if (x != 1) return;
            filled.waitTimeout(io, deadline) catch @panic("two slots never filled");
            const short: std.Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(20) } };
            fourth.waitTimeout(io, short) catch |err| switch (err) {
                error.Timeout => return,
                error.Canceled => @panic("unexpected cancellation"),
            };
            @panic("fourth item accepted while full");
        }
    };
    try z.worker(2, z.forEach(H.hold)).run(H{}, .{io});
    try equal(4, H.seen);
    try std.testing.expect(H.fourth.isSet());
}

test "a limit downstream of two queues unblocks the producer before its final fold" {
    const H = struct {
        pub const Item = u32;
        var exited: std.Io.Event = .unset;
        var total: u64 = 0;
        pub fn run(_: @This(), out: anytype) void {
            defer exited.set(io);
            for (1..1000) |n| if (out.push(@intCast(n)) == .done) return;
            @panic("producer never stopped");
        }
        fn record(x: u64) void {
            exited.waitTimeout(io, deadline) catch @panic("producer still blocked");
            total = x;
        }
    };
    const p = z.pipe(.{ z.worker(1, z.map(double)), z.worker(1, .{ z.take(3), z.fold(5, add), z.forEach(H.record) }) });
    try p.run(H{}, .{io});
    try equal(17, H.total);
}

test "a limit upstream of a queue drains the accepted prefix" {
    Sum.clear();
    const p = z.pipe(.{ z.take(3), z.worker(1, .{ z.fold(10, add), z.forEach(Sum.save) }) });
    try p.run(z.fromSlice(&data), .{io});
    try equal(16, Sum.total);
    try equal(1, Sum.calls);
}

test "two workers overlap and emit into a serialized continuation in completion order" {
    const H = struct {
        var second: std.Io.Event = .unset;
        var log: [2]u32 = undefined;
        var n: usize = 0;
        fn wait(x: u32) u32 {
            if (x == 1) second.waitTimeout(io, deadline) catch @panic("workers did not overlap");
            return x;
        }
        fn save(x: u32) void {
            log[n] = x;
            n += 1;
            if (x == 2) second.set(io);
        }
    };
    const p = z.pipe(.{ z.concurrent(2, z.map(H.wait)), z.forEach(H.save) });
    try p.run(z.fromSlice(data[0..2]), .{io});
    try slice(u32, &.{ 2, 1 }, H.log[0..H.n]);
}

test "a local stop retires only that worker and each private fold runs once" {
    Sum.clear();
    const p = z.pipe(.{ z.concurrent(3, .{ z.take(1), z.fold(10, add) }), z.forEach(Sum.save) });
    try p.run(z.fromSlice(&data), .{io});
    try equal(36, Sum.total);
    try equal(3, Sum.calls);
}

test "all readers retire before their final values need the producer" {
    const H = struct {
        pub const Item = u32;
        var exited: std.Io.Event = .unset;
        pub fn run(_: @This(), out: anytype) void {
            defer exited.set(io);
            for (1..1000) |n| if (out.push(@intCast(n)) == .done) return;
            @panic("producer did not observe the end");
        }
        fn wait(x: u64) u64 {
            exited.waitTimeout(io, deadline) catch @panic("producer still writing");
            return x;
        }
    };
    Sum.clear();
    const p = z.pipe(.{ z.concurrent(2, .{ z.take(1), z.fold(0, add), z.map(H.wait) }), z.forEach(Sum.save) });
    try p.run(H{}, .{io});
    try equal(3, Sum.total);
    try equal(2, Sum.calls);
}

test "the gate accepts 4096 different values exactly once with no overlapping calls" {
    const H = struct {
        var entered: std.atomic.Value(bool) = .init(false);
        var seen: [4096]u8 = @splat(0);
        fn save(x: u32) void {
            if (entered.swap(true, .acq_rel)) @panic("overlapping downstream calls");
            defer entered.store(false, .release);
            seen[x / 2] += 1;
        }
    };
    var items: [4096]u32 = undefined;
    for (&items, 0..) |*item, i| item.* = @intCast(i);
    const p = z.pipe(.{ z.worker(4, .{}), z.concurrent(4, z.map(double)), z.forEach(H.save) });
    try equal(5, comptime p.Instance(u32).tasks);
    try p.run(z.fromSlice(&items), .{io});
    for (H.seen) |count| try equal(1, count);
}

test "one queued branch closing leaves its sibling active" {
    const H = struct {
        var early: u64 = 0;
        var all: u64 = 0;
        fn saveEarly(x: u64) void {
            early = x;
        }
        fn saveAll(x: u64) void {
            all = x;
        }
    };
    const p = z.branch(.{
        z.worker(1, .{ z.take(1), z.fold(10, add), z.forEach(H.saveEarly) }),
        z.worker(2, .{ z.fold(20, add), z.forEach(H.saveAll) }),
    });
    try p.run(z.fromSlice(&data), .{io});
    try equal(11, H.early);
    try equal(41, H.all);
}

test "an unmatched queued route flushes its seed and a stopped case keeps matching" {
    const H = struct {
        var left: u64 = 0;
        var right: u64 = 0;
        fn a(x: u64) void {
            left = x;
        }
        fn b(x: u64) void {
            right = x;
        }
    };
    const p = z.route(.{
        z.when(even, z.worker(1, .{ z.take(1), z.fold(10, add), z.forEach(H.a) })),
        z.otherwise(z.worker(1, .{ z.fold(20, add), z.forEach(H.b) })),
    });
    try p.run(z.fromSlice(&[_]u32{ 1, 3, 5 }), .{io});
    try equal(10, H.left);
    try equal(29, H.right);
    try p.run(z.fromSlice(&data), .{io});
    try equal(12, H.left);
    try equal(29, H.right);
}

test "terminal workers consume each item exactly once" {
    const H = struct {
        var total: std.atomic.Value(u32) = .init(0);
        fn addValue(x: u32) void {
            _ = total.fetchAdd(x, .monotonic);
        }
    };
    const p = z.concurrent(2, z.forEach(H.addValue));
    try p.run(z.fromSlice(&data), .{io});
    try equal(21, H.total.load(.acquire));
}

test "one queue needs one worker" {
    var backend: std.Io.Threaded = .init(std.testing.allocator, .{ .concurrent_limit = .limited(1) });
    defer backend.deinit();
    Sum.clear();
    const p = z.worker(2, .{ z.fold(0, add), z.forEach(Sum.save) });
    try p.run(z.fromSlice(&data), .{backend.io()});
    try equal(21, Sum.total);
}

test "partial startup failure suppresses all finalizers and never starts the source" {
    var backend: std.Io.Threaded = .init(std.testing.allocator, .{ .concurrent_limit = .limited(1) });
    defer backend.deinit();
    const H = struct {
        pub const Item = u32;
        var started = false;
        pub fn run(_: @This(), _: anytype) void {
            started = true;
        }
    };
    Sum.clear();
    const p = z.branch(.{
        z.worker(1, .{ z.fold(10, add), z.forEach(Sum.save) }),
        z.worker(1, z.forEach(Hide.ignore)),
    });
    try std.testing.expectError(error.ConcurrencyUnavailable, p.run(H{}, .{backend.io()}));
    try std.testing.expect(!H.started);
    try equal(0, Sum.calls);
}

const Hide = struct {
    fn ignore(_: u32) void {}
};

test "cancellation while the producer is blocked releases all tasks without a final fold" {
    const H = struct {
        var entered: std.Io.Event = .unset;
        var full: std.Io.Event = .unset;
        var left: std.Io.Event = .unset;
        pub const Item = u32;
        pub fn run(_: @This(), out: anytype) void {
            for (1..100) |i| {
                if (i == 3) full.set(io);
                if (out.push(@intCast(i)) == .done) return;
            }
        }
        fn hold(x: u32) u32 {
            entered.set(io);
            defer left.set(io);
            io.sleep(.fromSeconds(3), .awake) catch {};
            return x;
        }
        fn runPipe() anyerror!void {
            const p = z.worker(1, .{ z.map(hold), z.fold(7, add), z.forEach(Sum.save) });
            try p.run(@This(){}, .{io});
        }
    };
    Sum.clear();
    var pending = try io.concurrent(H.runPipe, .{});
    defer _ = pending.cancel(io) catch {};
    try H.entered.waitTimeout(io, deadline);
    try H.full.waitTimeout(io, deadline);
    try std.testing.expectError(error.Canceled, pending.cancel(io));
    try std.testing.expect(H.left.isSet());
    try equal(0, Sum.calls);
}

test "canceling while draining joins workers even if handlers consume cancellation" {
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
        fn runPipe() anyerror!void {
            const p = z.pipe(.{ z.concurrent(2, z.map(hold)), z.fold(7, add), z.forEach(Sum.save) });
            try p.run(z.fromSlice(data[0..4]), .{io});
        }
    };
    Sum.clear();
    var pending = try io.concurrent(H.runPipe, .{});
    defer _ = pending.cancel(io) catch {};
    try H.entered.waitTimeout(io, deadline);
    try std.testing.expectError(error.Canceled, pending.cancel(io));
    try equal(2, H.left.load(.acquire));
    try equal(0, Sum.calls);
}

test "a consumer stop is visible when no later input reaches the queue" {
    const H = struct {
        var seen: std.Io.Event = .unset;
        var flow: z.Flow = .more;
        pub const Item = u32;
        pub fn run(_: @This(), out: anytype) void {
            _ = out.push(2);
            seen.waitTimeout(io, deadline) catch @panic("consumer did not finish");
            flow = out.push(3);
        }
        fn save(_: u64) void {
            seen.set(io);
        }
    };
    const p = z.pipe(.{ z.filter(even), z.worker(1, .{ z.take(1), z.fold(0, add), z.forEach(H.save) }) });
    try p.run(H{}, .{io});
    try equal(.done, H.flow);
}

test "the final consumer wakes a parked source through two queues" {
    const H = struct {
        pub const Item = u32;
        var returned: std.Io.Event = .unset;
        var total: u64 = 0;
        pub fn run(_: @This(), out: anytype) void {
            _ = out.push(3);
            out.wait(deadline) catch @panic("no upstream stop");
            returned.set(io);
        }
        fn save(x: u64) void {
            returned.waitTimeout(io, deadline) catch @panic("fold ran before retirement");
            total = x;
        }
    };
    const p = z.pipe(.{ z.worker(1, z.map(double)), z.worker(1, .{ z.take(1), z.fold(1, add), z.forEach(H.save) }) });
    try p.run(H{}, .{io});
    try equal(7, H.total);
}

test "the first queued path can finish without closing the other path" {
    const H = struct {
        pub const Item = u32;
        var first: std.Io.Event = .unset;
        var second: u64 = 0;
        pub fn run(_: @This(), out: anytype) void {
            _ = out.push(1);
            first.waitTimeout(io, deadline) catch @panic("first path did not finish");
            _ = out.push(2);
            out.wait(deadline) catch @panic("last path did not wake source");
        }
        fn early(_: u64) void {
            first.set(io);
        }
        fn late(x: u64) void {
            second = x;
        }
    };
    const p = z.branch(.{
        z.worker(1, .{ z.take(1), z.fold(0, add), z.forEach(H.early) }),
        z.worker(1, .{ z.take(2), z.fold(0, add), z.forEach(H.late) }),
    });
    try p.run(H{}, .{io});
    try equal(3, H.second);
}

test "completion suppresses final emission upstream of a retired queue" {
    const H = struct {
        pub const Item = u32;
        var calls: usize = 0;
        pub fn apply(_: *@This(), x: u32) z.Emit(u32) {
            return .{ .one = x };
        }
        pub fn flush(_: *@This()) z.Emit(u32) {
            calls += 1;
            return .skip;
        }
        pub fn run(_: @This(), out: anytype) void {
            _ = out.push(3);
            out.wait(deadline) catch @panic("consumer did not retire");
        }
    };
    const p = z.pipe(.{ z.transform(H), z.worker(1, .{ z.take(1), z.forEach(Hide.ignore) }) });
    try p.run(H{}, .{io});
    try equal(0, H.calls);
}

test "an entirely filtered source can be canceled without flushing" {
    const H = struct {
        pub const Item = u32;
        var entered: std.Io.Event = .unset;
        pub fn run(_: @This(), out: anytype) void {
            entered.set(io);
            while (out.push(1) == .more) {}
        }
        fn drive() anyerror!void {
            const p = z.pipe(.{ z.filter(even), z.worker(1, .{ z.fold(10, add), z.forEach(Sum.save) }) });
            try p.run(@This(){}, .{io});
        }
    };
    Sum.clear();
    var pending = try io.concurrent(H.drive, .{});
    defer _ = pending.cancel(io) catch {};
    try H.entered.waitTimeout(io, deadline);
    try std.testing.expectError(error.Canceled, pending.cancel(io));
    try equal(0, Sum.calls);
}

test "an error union stays an item across both kinds of task boundary" {
    const H = struct {
        const Value = error{Odd}!u32;
        fn toItem(x: u32) Value {
            return if (even(x)) x else error.Odd;
        }
        fn value(x: Value) u32 {
            return x catch 100;
        }
    };
    Sum.clear();
    const p = z.pipe(.{ z.map(H.toItem), z.worker(2, .{}), z.concurrent(2, z.map(H.value)), z.fold(0, add), z.forEach(Sum.save) });
    try p.run(z.fromSlice(&data), .{io});
    try equal(312, Sum.total);
    try equal(1, Sum.calls);
}

test "a source may return from wait on cancellation without swallowing it" {
    const H = struct {
        pub const Item = u32;
        var entered: std.Io.Event = .unset;

        pub fn run(_: @This(), out: anytype) void {
            entered.set(io);
            const until = deadline.toDeadline(io);
            while (until.toDurationFromNow(io).?.raw.toNanoseconds() > 0) {
                out.wait(until) catch |err| switch (err) {
                    error.Canceled => return,
                    error.Timeout => continue,
                };
                return;
            }
            @panic("parked source did not observe cancellation");
        }

        fn drive() anyerror!void {
            const p = z.worker(1, .{ z.fold(9, add), z.forEach(Sum.save) });
            try p.run(@This(){}, .{io});
        }
    };
    Sum.clear();
    var pending = try io.concurrent(H.drive, .{});
    defer _ = pending.cancel(io) catch {};
    try H.entered.waitTimeout(io, deadline);
    try std.testing.expectError(error.Canceled, pending.cancel(io));
    try equal(0, Sum.calls);
}
