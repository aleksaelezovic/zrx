const std = @import("std");
const z = @import("zrx");
const io = std.testing.io;
const equal = std.testing.expectEqual;
const expect = std.testing.expect;
const deadline: std.Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(3) } };

test "a worker stays busy until its push returns even when its inbox is empty" {
    const H = struct {
        pub const Item = u32;
        entered: std.Io.Event = .unset,
        last: std.Io.Event = .unset,
        seen: [20]u8 = @splat(0),

        pub fn run(self: *@This(), _: @This(), out: anytype) void {
            if (out.push(0) == .done) @panic("early stop");
            self.entered.waitTimeout(io, deadline) catch @panic("first item never arrived");
            for (1..20) |i| if (out.push(@intCast(i)) == .done) @panic("early stop");
        }

        fn busy(self: *@This(), x: u32) u32 {
            if (x == 0) {
                self.entered.set(io);
                self.last.waitTimeout(io, deadline) catch @panic("work stranded behind the busy worker");
            }
            return x;
        }

        fn save(self: *@This(), x: u32) void {
            self.seen[x] += 1;
            if (x == 19) self.last.set(io);
        }
    };
    var h: H = .{};
    const p = z.pipe(.{ z.concurrent(2, z.map(H.busy)), z.forEach(H.save) });
    try p.run(H{}, .{ io, &h });
    for (h.seen) |seen| try equal(1, seen);
}

test "a busy first match owns the item without retrying its predicate" {
    const H = struct {
        pub const Item = u32;
        entered: std.Io.Event = .unset,
        third: std.Io.Event = .unset,
        seen: [3]u32 = @splat(0),
        tests: u32 = 0,
        fallthrough: u32 = 0,

        pub fn run(self: *@This(), _: @This(), out: anytype) void {
            _ = out.push(0);
            self.entered.waitTimeout(io, deadline) catch @panic("worker never started");
            _ = out.push(1);
            _ = out.push(2);
        }

        fn matches(self: *@This(), x: u32) bool {
            self.tests += 1;
            if (x == 2) self.third.set(io);
            return true;
        }

        fn hold(self: *@This(), x: u32) void {
            if (x == 0) {
                self.entered.set(io);
                self.third.waitTimeout(io, deadline) catch @panic("the third item never reached its predicate");
            }
            self.seen[x] += 1;
        }

        fn fallback(self: *@This(), _: u32) void {
            self.fallthrough += 1;
        }
    };
    var h: H = .{};
    const p = z.route(.{
        z.when(H.matches, z.worker(1, z.forEach(H.hold))),
        z.otherwise(z.forEach(H.fallback)),
    });
    try p.run(H{}, .{ io, &h });
    try equal(3, h.tests);
    try equal(0, h.fallthrough);
    try std.testing.expectEqualSlices(u32, &.{ 1, 1, 1 }, &h.seen);
}

test "when every worker retires a waiting producer wakes before private flushes" {
    const H = struct {
        pub const Item = u32;
        blocked: std.Io.Event = .unset,
        stopped: std.Io.Event = .unset,
        accepted: usize = 0,
        total: u32 = 0,

        pub fn run(self: *@This(), _: @This(), out: anytype) void {
            defer self.stopped.set(io);
            for (1..100) |i| {
                if (i == 3) self.blocked.set(io);
                if (out.push(@intCast(i)) == .done) return;
                self.accepted += 1;
            }
            @panic("producer missed stop");
        }

        fn limit(self: *@This(), x: u32) u32 {
            self.blocked.waitTimeout(io, deadline) catch @panic("producer stopped before both workers ran");
            return x;
        }

        fn save(self: *@This(), x: u32) void {
            self.stopped.waitTimeout(io, deadline) catch @panic("producer still waiting");
            self.total += x;
        }
    };
    var h: H = .{};
    const p = z.pipe(.{ z.concurrent(2, .{ z.map(H.limit), z.take(1), z.fold(0, add) }), z.forEach(H.save) });
    try p.run(H{}, .{ io, &h });
    try equal(3, h.total);
    try expect(h.accepted >= 2 and h.accepted <= 4);
}

fn add(a: u32, b: u32) u32 {
    return a + b;
}

test "worker-local limits do not leave gaps in the consumed prefix" {
    const H = struct {
        sum: u32 = 0,
        workers: usize = 0,
        fn save(self: *@This(), x: u32) void {
            self.sum += x;
            self.workers += 1;
        }
    };
    const p = z.pipe(.{ z.concurrent(4, .{ z.take(3), z.fold(10, add) }), z.forEach(H.save) });
    var data: [33]u32 = undefined;
    for (&data, 1..) |*value, i| value.* = @intCast(i);
    for (0..data.len + 1) |len| {
        var h: H = .{};
        try p.run(z.fromSlice(data[0..len]), .{ io, &h });
        const n: u32 = @intCast(@min(len, 12));
        try equal(4, h.workers);
        try equal(40 + n * (n + 1) / 2, h.sum);
    }
}

test "canceling a producer waiting for availability joins all selected workers" {
    const H = struct {
        pub const Item = u32;
        entered: std.atomic.Value(usize) = .init(0),
        exited: std.atomic.Value(usize) = .init(0),
        busy: std.Io.Event = .unset,
        waiting: std.Io.Event = .unset,

        pub fn run(self: *@This(), _: @This(), out: anytype) void {
            for (1..100) |i| {
                if (i == 3) self.waiting.set(io);
                if (out.push(@intCast(i)) == .done) return;
            }
        }

        fn hold(self: *@This(), _: u32) void {
            if (self.entered.fetchAdd(1, .acq_rel) == 1) self.busy.set(io);
            defer _ = self.exited.fetchAdd(1, .acq_rel);
            io.sleep(.fromSeconds(3), .awake) catch {};
        }

        fn start(self: *@This()) anyerror!void {
            try z.concurrent(2, z.forEach(hold)).run(@This(){}, .{ io, self });
        }
    };
    var h: H = .{};
    var run = try io.concurrent(H.start, .{&h});
    defer _ = run.cancel(io) catch {};
    try h.busy.waitTimeout(io, deadline);
    try h.waiting.waitTimeout(io, deadline);
    try std.testing.expectError(error.Canceled, run.cancel(io));
    try equal(2, h.exited.load(.acquire));
}

test "all four declarations lower to fork_join without changing Flow" {
    const H = struct {
        fn match(_: u32) bool {
            return true;
        }
    };
    const body = z.take(1);
    const fan = z.branch(.{ body, body });
    const route = z.route(.{ z.when(H.match, body), z.otherwise(body) });
    const queued = z.worker(2, body);
    const shared = z.concurrent(3, body);
    try equal(4, @typeInfo(z.Pipe).@"union".field_types.len);
    try equal(2, @typeInfo(z.Flow).@"enum".field_names.len);
    inline for (.{ fan, route, queued, shared }) |p| try expect(p == .fork_join);
    try equal(2, fan.fork_join.children.len);
    try equal(2, route.fork_join.children.len);
    try equal(1, queued.fork_join.children.len);
    try equal(3, shared.fork_join.children.len);
    inline for (.{ fan, route, queued, shared }) |p| {
        const Source = p.fork_join.source.Instance(u32);
        try expect(@hasDecl(Source, "push"));
        try expect(@hasDecl(Source, "run") == (p.Instance(u32).tasks > 0));
    }
    try expect(queued.fork_join.source == z.concurrent(2, body).fork_join.source);
    try expect(fan.fork_join.source != route.fork_join.source);
    try equal(0, comptime fan.Instance(u32).tasks);
    try equal(0, comptime route.Instance(u32).tasks);
    try equal(1, comptime queued.Instance(u32).tasks);
    try equal(3, comptime shared.Instance(u32).tasks);
}

test "concurrent counts waiting slots separately from busy workers" {
    const H = struct {
        pub const Item = u32;
        busy: std.Io.Event = .unset,
        filled: std.Io.Event = .unset,
        fifth: std.Io.Event = .unset,
        entered: std.atomic.Value(u32) = .init(0),
        total: std.atomic.Value(u32) = .init(0),

        pub fn run(self: *@This(), _: @This(), out: anytype) void {
            for (1..3) |n| if (out.push(@intCast(n)) == .done) @panic("early stop");
            self.busy.waitTimeout(io, deadline) catch @panic("workers did not overlap");
            for (3..5) |n| if (out.push(@intCast(n)) == .done) @panic("early stop");
            self.filled.set(io);
            _ = out.push(5);
            self.fifth.set(io);
        }

        fn hold(self: *@This(), x: u32) void {
            _ = self.total.fetchAdd(x, .monotonic);
            if (x > 2) return;
            if (self.entered.fetchAdd(1, .acq_rel) == 1) self.busy.set(io);
            self.filled.waitTimeout(io, deadline) catch @panic("no room for two waiting inputs");
            if (x == 1) {
                const short: std.Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(20) } };
                self.fifth.waitTimeout(io, short) catch |err| switch (err) {
                    error.Timeout => return,
                    error.Canceled => @panic("unexpected cancellation"),
                };
                @panic("fifth input accepted while full");
            }
            self.fifth.waitTimeout(io, deadline) catch @panic("producer did not resume");
        }
    };
    var h: H = .{};
    try z.concurrent(2, z.forEach(H.hold)).run(H{}, .{ io, &h });
    try equal(15, h.total.load(.acquire));
}

test "a worker body and its continuation append through nested asynchronous joins" {
    const H = struct {
        fn inc(x: u32) u32 {
            return x + 1;
        }
        fn even(x: u32) bool {
            return x % 2 == 0;
        }
        fn save(out: *u32, x: u32) void {
            out.* = x;
        }
    };
    const routes = z.route(.{
        z.when(H.even, z.worker(1, z.map(H.inc))),
        z.otherwise(z.map(H.inc)),
    });
    const split = z.branch(.{ z.worker(2, z.map(H.inc)), z.map(H.inc) });
    const start = z.worker(1, .{ routes, z.map(H.inc), split });
    const p = z.pipe(.{ start, z.map(H.inc), z.concurrent(3, z.map(H.inc)), z.fold(7, add), z.forEach(H.save) });
    var sum: u32 = 0;
    try p.run(z.fromSlice(&[_]u32{ 0, 1, 2, 3, 4, 5 }), .{ io, &sum });
    try equal(7 + 2 * (15 + 6 * 5), sum);
}

test "route owns the match even when the selected pool has stopped" {
    const H = struct {
        pub const Item = u32;
        closed: std.Io.Event = .unset,
        evens: u32 = 0,
        other: u32 = 0,

        pub fn run(self: *@This(), _: @This(), out: anytype) void {
            _ = out.push(2);
            self.closed.waitTimeout(io, deadline) catch @panic("pool did not close");
            _ = out.push(4);
            _ = out.push(3);
        }
        fn even(x: u32) bool {
            return x % 2 == 0;
        }
        fn save(self: *@This(), x: u32) void {
            self.evens += x;
            self.closed.set(io);
        }
        fn fallback(self: *@This(), x: u32) void {
            self.other += x;
        }
    };
    var h: H = .{};
    const p = z.route(.{
        z.when(H.even, z.concurrent(1, .{ z.take(1), z.fold(0, add), z.forEach(H.save) })),
        z.otherwise(z.forEach(H.fallback)),
    });
    try p.run(H{}, .{ io, &h });
    try equal(2, h.evens);
    try equal(3, h.other);
}

test "a wide route and branch specialize without a caller-supplied evaluation quota" {
    const H = struct {
        fn matches(x: u32) bool {
            return x == 1;
        }
        fn id(x: u32) u32 {
            return x;
        }
        fn save(sum: *u32, x: u32) void {
            sum.* += x;
        }
    };
    const n = 64;
    const one = z.map(H.id);
    const arm = z.when(H.matches, one);
    const cases = comptime blk: {
        var items: @Tuple(&@as([n]type, @splat(@TypeOf(arm)))) = undefined;
        for (0..n) |i| items[i] = arm;
        break :blk items;
    };
    const paths = comptime blk: {
        var items: @Tuple(&@as([n]type, @splat(z.Pipe))) = undefined;
        for (0..n) |i| items[i] = one;
        break :blk items;
    };
    const p = z.pipe(.{ z.route(cases), z.branch(paths), z.forEach(H.save) });
    const group = z.concurrent(2, p);
    try equal(2, comptime group.Instance(u32).tasks);
    try equal(0, comptime p.Instance(u32).tasks);
    var sum: u32 = 0;
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 1 }), .{&sum});
    try equal(2 * n, sum);
}

test "one stateless reader needs no extra sequence state" {
    const H = struct {
        fn id(x: u32) u32 {
            return x;
        }
    };
    const bare = z.worker(1, .{});
    const one = z.concurrent(1, z.map(H.id));
    const flat = z.pipe(.{ bare, z.map(H.id) });
    try equal(@sizeOf(bare.Instance(u32)), @sizeOf(one.Instance(u32)));
    try expect(one.Instance(u32) == flat.Instance(u32));
}

test "a single reader returns its last value without a second emission on close" {
    const H = struct {
        pub fn apply(_: *@This(), x: u32) z.Emit(u32) {
            return .{ .last = x };
        }

        pub fn flush(_: *@This()) z.Emit(u32) {
            return .{ .one = 7 };
        }

        fn save(total: *u32, x: u32) void {
            total.* += x;
        }
    };
    const body = z.transform(H);
    inline for (.{ z.worker(2, body), z.concurrent(1, body) }) |one| {
        const b = z.branch(.{ one, z.take(0) });
        const p = z.pipe(.{ b, z.forEach(H.save) });
        var total: u32 = 0;
        try p.run(z.fromSlice(&[_]u32{}), .{ io, &total });
        try equal(7, total);
        total = 0;
        try p.run(z.fromSlice(&[_]u32{ 4, 6, 8 }), .{ io, &total });
        try equal(4, total);
    }
}
