const std = @import("std");
const z = @import("zrx");
const io = std.testing.io;
const expect = std.testing.expect;
const equal = std.testing.expectEqual;
const deadline: std.Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(700) } };

test "a stopped join releases a sender parked on the terminal sibling without dropping its accepted prefix" {
    const H = struct {
        pub const Item = u32;
        filling: std.Io.Event = .unset,
        left: std.Io.Event = .unset,
        timeout: std.atomic.Value(bool) = .init(false),
        total: u32 = 0,

        pub fn run(self: *@This(), out: anytype) void {
            defer self.left.set(io);
            for (1..7) |n| {
                if (n == 3) self.filling.set(io);
                if (out.push(@intCast(n)) == .done) return;
            }
        }
        fn waitSource(self: *@This(), x: u32) void {
            if (x == 1) self.left.waitTimeout(io, deadline) catch {
                self.timeout.store(true, .release);
            };
            self.total += x;
        }
        fn afterFill(self: *@This(), x: u32) u32 {
            self.filling.waitTimeout(io, deadline) catch {
                self.timeout.store(true, .release);
            };
            return x;
        }
        fn ignore(_: u32) void {}
    };
    const S = struct {
        pub const Item = u32;
        h: *H,
        pub fn run(self: @This(), out: anytype) void {
            self.h.run(out);
        }
    };
    var h: H = .{};
    const b = z.branch(.{ z.worker(1, z.forEach(H.waitSource)), z.worker(3, z.map(H.afterFill)) });
    try z.pipe(.{ b, z.take(1), z.forEach(H.ignore) }).run(S{ .h = &h }, .{ io, &h });
    try expect(!h.timeout.load(.acquire));
    try equal(3, h.total);
}
test "a terminal path can still flush into its own worker on shared stop" {
    const H = struct {
        fn store(total: *u32, x: u32) void {
            total.* = x;
        }
        fn add(a: u32, x: u32) u32 {
            return a + x;
        }
        fn id(x: u32) u32 {
            return x;
        }
        fn discard(_: u32) void {}
    };
    const b = z.branch(.{ .{ z.fold(5, H.add), z.worker(1, z.forEach(H.store)) }, z.map(H.id) });
    var total: u32 = 0;
    try z.pipe(.{ b, z.take(1), z.forEach(H.discard) }).run(z.fromSlice(&[_]u32{ 3, 4, 5 }), .{ io, &total });
    try equal(8, total);
}

test "a grandparent join can release a producer waiting inside a nested route" {
    const H = struct {
        pub const Item = u32;
        full: std.Io.Event = .unset,
        left: std.Io.Event = .unset,
        expired: std.atomic.Value(bool) = .init(false),
        total: u32 = 0,

        pub fn run(self: *@This(), _: @This(), out: anytype) void {
            defer self.left.set(io);
            for (1..7) |n| {
                if (n == 3) self.full.set(io);
                if (out.push(@intCast(n)) == .done) return;
            }
        }
        fn hold(self: *@This(), x: u32) void {
            if (x == 1) self.left.waitTimeout(io, deadline) catch {
                self.expired.store(true, .release);
            };
            self.total += x;
        }
        fn ready(self: *@This(), x: u32) u32 {
            self.full.waitTimeout(io, deadline) catch {
                self.expired.store(true, .release);
            };
            return x;
        }
        fn ignore(_: u32) void {}
    };
    var h: H = .{};
    const inner = z.route(.{z.otherwise(z.worker(1, z.forEach(H.hold)))});
    const b = z.branch(.{ inner, z.worker(2, z.map(H.ready)) });
    try z.pipe(.{ b, z.take(1), z.forEach(H.ignore) }).run(H{}, .{ io, &h });
    try expect(!h.expired.load(.acquire));
    try equal(3, h.total);
}

const Resource = struct {
    live: std.atomic.Value(bool) = .init(false),
    acquired: u32 = 0,
    released: u32 = 0,
    seen: std.atomic.Value(u32) = .init(0),
    total: u64 = 0,

    const Handle = struct { owner: *Resource };
    fn acquire(self: *Resource) Handle {
        self.acquired += 1;
        self.live.store(true, .release);
        return .{ .owner = self };
    }
    fn release(h: Handle) void {
        std.debug.assert(h.owner.live.swap(false, .acq_rel));
        h.owner.released += 1;
    }
    fn twice(h: Handle, x: u32) u32 {
        std.debug.assert(h.owner.live.load(.acquire));
        _ = h.owner.seen.fetchAdd(1, .monotonic);
        return x * 2;
    }
    fn sum(a: u64, b: u32) u64 {
        return a + b;
    }
    fn add(a: u64, b: u64) u64 {
        return a + b;
    }
    fn save(h: Handle, x: u64) void {
        std.debug.assert(h.owner.live.load(.acquire));
        h.owner.total = x;
    }
};

test "DI spans multiple tasks and their flushes and starts fresh every run" {
    var r = Resource{};
    const deps = .{ z.resource(Resource.acquire, Resource.release), &r, io };
    const body = z.pipe(.{ z.map(Resource.twice), z.fold(1, Resource.sum) });
    const p = z.pipe(.{ z.worker(3, .{}), z.concurrent(3, body), z.fold(5, Resource.add), z.worker(1, z.forEach(Resource.save)) });
    for (1..4) |i| {
        try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4, 5, 6 }), deps);
        try equal(50, r.total);
        try equal(i, r.acquired);
        try equal(i, r.released);
        try equal(6 * i, r.seen.load(.acquire));
        try expect(!r.live.load(.acquire));
        r.total = 0;
    }
}
test "startup failure rolls resources back after already started tasks stop" {
    var r = Resource{};
    var threaded: std.Io.Threaded = .init(std.testing.allocator, .{ .concurrent_limit = .limited(1) });
    defer threaded.deinit();
    const deps = .{ threaded.io(), &r, z.resource(Resource.acquire, Resource.release) };
    const p = z.pipe(.{ z.concurrent(3, z.map(Resource.twice)), z.fold(5, Resource.sum), z.forEach(Resource.save) });
    try std.testing.expectError(error.ConcurrencyUnavailable, p.run(z.fromSlice(&[_]u32{ 1, 2, 3 }), deps));
    try equal(1, r.acquired);
    try equal(1, r.released);
    try equal(0, r.seen.load(.acquire));
    try equal(0, r.total);
}
test "flatten and stateful policies in a worker send typed results through one shared tail" {
    const H = struct {
        fn positive(v: u32) bool {
            return v > 0;
        }
        fn negative(v: u32) u32 {
            return 10 - v;
        }
        fn twice(v: u32) u32 {
            return v * 2;
        }
        fn write(s: *u64, total: u64) void {
            s.* = total;
        }
    };
    const path = z.route(.{ z.when(H.positive, z.map(H.twice)), z.otherwise(z.map(H.negative)) });
    const b = z.branch(.{ path, z.take(2) });
    var written: u64 = 0;
    const p = z.pipe(.{ z.worker(2, .{ z.flatten(), b }), z.fold(0, Resource.sum), z.forEach(H.write) });
    try p.run(z.fromSlice(&[_][2]u32{ .{ 0, 1 }, .{ 2, 3 } }), .{ io, &written });
    try equal(23, written);
}

test "a single explicit body can hand off again" {
    var r = Resource{};
    const p = z.worker(1, .{ z.map(Resource.twice), z.worker(1, .{ z.fold(0, Resource.sum), z.forEach(Resource.save) }) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{ io, &r, z.resource(Resource.acquire, Resource.release) });
    try equal(12, r.total);
}

test "queue control errors stay distinct from error union items" {
    const H = struct {
        const Value = error{ Closed, Canceled }!u32;
        fn item(x: u32) Value {
            return switch (x) {
                1 => error.Closed,
                2 => error.Canceled,
                else => x,
            };
        }
        fn decode(v: Value) u32 {
            return v catch |e| switch (e) {
                error.Closed => 100,
                error.Canceled => 200,
            };
        }
        fn store(sum: *u32, x: u32) void {
            sum.* += x;
        }
    };
    var total: u32 = 0;
    const p = z.pipe(.{ z.map(H.item), z.worker(1, .{}), z.concurrent(2, z.map(H.decode)), z.forEach(H.store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{ io, &total });
    try equal(303, total);
}

test "nested and flat worker declarations have the same specialized instance" {
    const a = z.worker(8, .{ z.map(Resource.twice), z.fold(0, Resource.sum), z.forEach(Resource.save) });
    const b = z.pipe(.{ z.worker(8, .{}), z.map(Resource.twice), z.fold(0, Resource.sum), z.forEach(Resource.save) });
    try expect(a.Instance(u32) == b.Instance(u32));
}

test "one shared fold after two tasks or one per task" {
    const H = struct {
        fn store(out: *u64, value: u64) void {
            out.* = value;
        }
    };
    var x: u64 = 0;
    const src = z.fromSlice(&[_]u32{ 1, 2, 3, 4 });
    const p = z.pipe(.{ z.concurrent(2, z.fold(10, Resource.sum)), z.fold(0, Resource.add), z.forEach(H.store) });
    try p.run(src, .{ io, &x });
    try equal(30, x);
    const q = z.pipe(.{ z.concurrent(2, z.take(8)), z.fold(10, Resource.sum), z.forEach(H.store) });
    try q.run(src, .{ io, &x });
    try equal(20, x);
}
