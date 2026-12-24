const std = @import("std");
const z = @import("zrx");
const io = std.testing.io;
const eq = std.testing.expectEqual;
fn add(a: u64, b: u64) u64 {
    return a + b;
}
fn inc(a: u64) u64 {
    return a + 1;
}
fn sum(a: *u64, b: u64) void {
    a.* += b;
}
const data = [_]u64{ 1, 2, 3, 4, 5, 6 };
test "ordered queue" {
    var v: u64 = 0;
    try z.pipe(.{ z.queue(1), z.map(inc), z.forEach(sum) }).run(z.fromSlice(&data), .{ io, &v });
    try eq(27, v);
}
test "workers" {
    var v: u64 = 0;
    try z.pipe(.{ z.concurrent(4, .{ z.map(inc), z.fold(0, add) }), z.forEach(sum) }).run(z.fromSlice(&data), .{ io, &v });
    try eq(27, v);
}
test "branch" {
    var v: u64 = 0;
    try z.pipe(.{ z.branch(.{ .{ z.queue(1), z.map(inc) }, z.concurrent(2, z.map(inc)) }), z.fold(0, add), z.forEach(sum) }).run(z.fromSlice(&data), .{ io, &v });
    try eq(54, v);
}

fn even(v: u64) bool {
    return v % 2 == 0;
}
fn endless(out: anytype) !void {
    while (!out.stopped()) out.push(.{ .item = 1 });
}
fn finite(out: anytype) !void {
    out.push(.{ .item = 8 });
    out.push(.end);
}
const Log = struct {
    items: [64]u64 = undefined,
    n: usize = 0,
    fn record(log: *Log, v: u64) void {
        log.items[log.n] = v;
        log.n += 1;
    }
};
test "ordered queue, nested continuation and last item" {
    var log = Log{};
    const p = z.pipe(.{ z.queue(1), z.queue(2), z.map(inc), z.forEach(Log.record) });
    try p.run(z.fromSlice(&data), .{ io, &log });
    try p.run(z.fromProducer(u64, finite), .{ io, &log });
    try std.testing.expectEqualSlices(u64, &.{ 2, 3, 4, 5, 6, 7, 9 }, log.items[0..log.n]);
}
test "a bare queue in each branch rejoins once per run" {
    var log = Log{};
    const path = z.queue(1);
    const p = z.pipe(.{ z.branch(.{ path, path }), z.fold(0, add), z.forEach(Log.record) });
    try p.run(z.fromSlice(&data), .{ io, &log });
    try p.run(z.fromSlice(data[0..0]), .{ io, &log });
    try std.testing.expectEqualSlices(u64, &.{ 42, 0 }, log.items[0..log.n]);
}
test "a queued fold rejoins a direct path before the shared sink ends" {
    const path = z.pipe(.{ z.queue(1), z.fold(0, add) });
    const both = z.branch(.{ z.map(inc), path });
    const p = z.pipe(.{ both, z.fold(0, add), z.forEach(Log.record) });
    var log = Log{};
    try p.run(z.fromSlice(data[0..2]), .{ io, &log });
    try p.run(z.fromSlice(data[0..0]), .{ io, &log });
    try std.testing.expectEqualSlices(u64, &.{ 8, 0 }, log.items[0..log.n]);
}
test "reused queues keep independent state after a synchronous branch" {
    var log = Log{};
    const path = z.pipe(.{ z.queue(1), z.take(2), z.fold(0, add) });
    const p = z.pipe(.{ z.branch(.{ z.map(inc), path, path }), z.fold(0, add), z.forEach(Log.record) });
    try p.run(z.fromSlice(&data), .{ io, &log });
    try std.testing.expectEqualSlices(u64, &.{33}, log.items[0..log.n]);
}
test "async exclusive route and broadcast join produce one final fold" {
    var log = Log{};
    const route = z.route(.{ z.when(even, .{ z.queue(1), z.map(inc) }), z.otherwise(z.concurrent(3, z.map(inc))) });
    const p = z.pipe(.{ z.branch(.{ route, z.map(inc) }), z.fold(0, add), z.forEach(Log.record) });
    try p.run(z.fromSlice(&data), .{ io, &log });
    try std.testing.expectEqualSlices(u64, &.{54}, log.items[0..log.n]);
}
test "each worker ends once even with empty input" {
    var log = Log{};
    const p = z.pipe(.{ z.concurrent(3, z.fold(7, add)), z.fold(0, add), z.forEach(Log.record) });
    try p.run(z.fromSlice(data[0..0]), .{ io, &log });
    try p.run(z.fromSlice(&data), .{ io, &log });
    try std.testing.expectEqualSlices(u64, &.{ 21, 42 }, log.items[0..log.n]);
}
test "one worker stopping does not shut down the others" {
    var log = Log{};
    try z.pipe(.{ z.concurrent(4, .{ z.take(1), z.fold(0, add) }), z.forEach(Log.record) }).run(z.fromProducer(u64, endless), .{ io, &log });
    try std.testing.expectEqualSlices(u64, &.{ 1, 1, 1, 1 }, log.items[0..log.n]);
}
test "terminal workers" {
    try z.concurrent(3, .{ z.take(1), z.drain() }).run(z.fromProducer(u64, endless), .{io});
}
test "early downstream stop after async join" {
    var v: u64 = 0;
    try z.pipe(.{ z.branch(.{ .{ z.queue(1), z.map(inc) }, z.concurrent(3, z.map(inc)) }), z.take(5), z.forEach(sum) }).run(z.fromProducer(u64, endless), .{ io, &v });
    try eq(10, v);
}
test "one queued branch stopping leaves siblings open" {
    var v: u64 = 0;
    try z.pipe(.{ z.branch(.{ .{ z.queue(1), z.take(1) }, .{ z.queue(1), z.take(6) } }), z.fold(0, add), z.forEach(sum) }).run(z.fromProducer(u64, endless), .{ io, &v });
    try eq(7, v);
}
test "take before a queue flushes" {
    var v: u64 = 0;
    try z.pipe(.{ z.take(3), z.queue(1), z.fold(2, add), z.forEach(sum) }).run(z.fromProducer(u64, endless), .{ io, &v });
    try eq(5, v);
}

const deadline: std.Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(2) } };

test "queue(2) accepts two waiting items while the sink holds the first" {
    const Probe = struct {
        full: std.Io.Event = .unset,
        fourth: std.Io.Event = .unset,
        log: Log = .{},

        fn emit(p: *@This(), out: anytype) !void {
            for (data[0..3]) |v| out.push(.{ .item = v });
            p.full.set(io);
            out.push(.{ .item = 4 });
            p.fourth.set(io);
        }

        fn hold(p: *@This(), x: u64) void {
            p.log.record(x);
            if (x != 1) return;
            p.full.waitTimeout(io, deadline) catch @panic("producer failed to fill both slots");
            const pause: std.Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(25) } };
            p.fourth.waitTimeout(io, pause) catch |err| switch (err) {
                error.Timeout => return,
                error.Canceled => @panic("unexpected cancellation"),
            };
            @panic("fourth push returned while both slots were full");
        }
    };
    var probe = Probe{};
    const p = z.pipe(.{ z.queue(2), z.forEach(Probe.hold) });
    try p.run(z.fromProducer(u64, Probe.emit), .{ io, &probe });
    try std.testing.expect(probe.fourth.isSet());
    try std.testing.expectEqualSlices(u64, data[0..4], probe.log.items[0..probe.log.n]);
}

const Wake = struct {
    returned: std.Io.Event = .unset,
    missed: std.atomic.Value(bool) = .init(false),
    fn producer(clock: std.Io, w: *Wake, out: anytype) !void {
        defer w.returned.set(clock);
        out.push(.{ .item = 1 });
        if (out.stopped()) return;
        out.push(.{ .item = 1 });
        if (out.stopped()) return;
        try out.wait(clock);
    }
    fn awaitSource(clock: std.Io, w: *Wake, x: u64) u64 {
        w.returned.waitTimeout(clock, deadline) catch {
            w.missed.store(true, .release);
        };
        return x;
    }
};
test "a queued limit wakes a parked producer through two queues" {
    var w = Wake{};
    var v: u64 = 0;
    const p = z.pipe(.{ z.queue(1), z.map(inc), z.queue(1), z.take(1), z.forEach(sum) });
    try p.run(z.fromProducer(u64, Wake.producer), .{ io, &w, &v });
    try eq(2, v);
    try std.testing.expect(w.returned.isSet());
}
test "worker limits retire input before their last fold emits" {
    var w = Wake{};
    var v: u64 = 0;
    const p = z.pipe(.{ z.concurrent(2, .{ z.take(1), z.fold(0, add), z.map(Wake.awaitSource) }), z.forEach(sum) });
    try p.run(z.fromProducer(u64, Wake.producer), .{ io, &w, &v });
    try eq(2, v);
    try std.testing.expect(!w.missed.load(.acquire));
}

const Overlap = struct {
    second: std.Io.Event = .unset,
    failed: bool = false,
    fn work(clock: std.Io, s: *Overlap, x: u64) u64 {
        if (x == 1) s.second.waitTimeout(clock, deadline) catch {
            s.failed = true;
        };
        return x;
    }
    fn record(clock: std.Io, s: *Overlap, log: *Log, x: u64) void {
        log.record(x);
        if (x == 2) s.second.set(clock);
    }
};
test "a second worker emits while the first is blocked" {
    var o = Overlap{};
    var l = Log{};
    try z.pipe(.{ z.concurrent(2, z.map(Overlap.work)), z.forEach(Overlap.record) }).run(z.fromSlice(data[0..2]), .{ io, &o, &l });
    try std.testing.expect(!o.failed);
    try std.testing.expectEqualSlices(u64, &.{ 2, 1 }, l.items[0..l.n]);
}
test "each of 4096 items arrives exactly once at a serialized sink" {
    const Check = struct {
        seen: [4096]usize = @splat(0),
        active: std.atomic.Value(bool) = .init(false),
        fn record(c: *@This(), x: u64) void {
            if (c.active.swap(true, .acq_rel)) @panic("overlap");
            c.seen[x - 1] += 1;
            c.active.store(false, .release);
        }
    };
    var c = Check{};
    var inputs: [4096]u64 = undefined;
    for (&inputs, 0..) |*v, i| v.* = i;
    try z.pipe(.{ z.concurrent(4, z.map(inc)), z.forEach(Check.record) }).run(z.fromSlice(&inputs), .{ io, &c });
    for (c.seen) |seen| try eq(1, seen);
}

test "an error produced by a worker goes to the typed downstream handler" {
    var v: u64 = 0;
    const p = z.pipe(.{ z.concurrent(2, z.map(parse)), z.map(resolve), z.forEach(sum) });
    try p.run(z.fromSlice(&data), .{ io, &v });
    try eq(119, v);
}
const Block = struct {
    token: z.Cancellation = .{},
    entered: std.Io.Event = .unset,
    exited: std.atomic.Value(usize) = .init(0),
    count: std.atomic.Value(usize) = .init(0),
    full: std.Io.Event = .unset,
    fn producer(clock: std.Io, s: *Block, out: anytype) !void {
        for (0..100) |i| {
            if (i == 4) s.full.set(clock);
            out.push(.{ .item = i });
            if (out.stopped()) return;
        }
    }
    fn hold(clock: std.Io, s: *Block, x: u64) u64 {
        if (s.count.fetchAdd(1, .acq_rel) == 1) s.entered.set(clock);
        defer _ = s.exited.fetchAdd(1, .acq_rel);
        clock.sleep(.fromSeconds(10), .awake) catch {};
        return x;
    }
    fn drain(clock: std.Io, s: *Block) anyerror!void {
        try z.pipe(.{ z.concurrent(2, z.map(hold)), z.drain() }).run(z.fromSlice(data[0..4]), .{ clock, s });
    }
    fn run(clock: std.Io, s: *Block) anyerror!void {
        try z.pipe(.{ z.concurrent(2, z.map(hold)), z.drain() }).run(z.fromProducer(u64, producer), .{ clock, s, &s.token });
    }
};
test "external token and caller cancellation wake blocked tasks and join them" {
    for ([_]bool{ false, true }) |external| {
        var s = Block{};
        var future = try io.concurrent(Block.run, .{ io, &s });
        defer _ = future.cancel(io) catch {};
        try s.entered.waitTimeout(io, deadline);
        try s.full.waitTimeout(io, deadline);
        if (external) {
            s.token.cancel(io);
            try std.testing.expectError(error.Canceled, future.await(io));
        } else try std.testing.expectError(error.Canceled, future.cancel(io));
        try eq(2, s.exited.load(.acquire));
    }
}
test "cancellation during drain discards buffered work even if the handler catches cancellation" {
    var s = Block{};
    var future = try io.concurrent(Block.drain, .{ io, &s });
    defer _ = future.cancel(io) catch {};
    try s.entered.waitTimeout(io, deadline);
    try std.testing.expectError(error.Canceled, future.cancel(io));
    try eq(2, s.exited.load(.acquire));
}

test "one queue runs with one available worker" {
    var backend: std.Io.Threaded = .init(std.testing.allocator, .{ .concurrent_limit = .limited(1) });
    defer backend.deinit();
    var v: u64 = 0;
    try z.pipe(.{ z.queue(1), z.forEach(sum) }).run(z.fromSlice(&data), .{ backend.io(), &v });
    try eq(21, v);
}

test "run acquires dependencies before the queue starts" {
    var backend: std.Io.Threaded = .init(std.testing.allocator, .{ .concurrent_limit = .limited(1) });
    defer backend.deinit();
    const Seed = struct {
        fn acquire(clock: std.Io) !u64 {
            var task = try clock.concurrent(inc, .{@as(u64, 0)});
            try eq(1, task.await(clock));
            return error.SeedRejected;
        }
    };
    const seed = z.resource(u64, Seed.acquire, null);
    const p = z.pipe(.{ z.queue(1), z.fold(u64, add), z.drain() });
    try std.testing.expectError(error.SeedRejected, p.run(z.fromSlice(&data), .{ backend.io(), seed }));
}
test "partial worker startup reports unavailability and joins launched tasks" {
    var backend: std.Io.Threaded = .init(std.testing.allocator, .{ .concurrent_limit = .limited(2) });
    defer backend.deinit();
    var v: u64 = 0;
    const Probe = struct {
        fn source(started: *bool, out: anytype) !void {
            started.* = true;
            out.push(.{ .item = 1 });
        }
    };
    var started = false;
    const p = z.pipe(.{ z.queue(1), z.map(inc), z.concurrent(4, z.map(inc)), z.forEach(sum) });
    try std.testing.expectError(error.ConcurrencyUnavailable, p.run(z.fromProducer(u64, Probe.source), .{ backend.io(), &v, &started }));
    try std.testing.expect(!started);
    try eq(0, v);
}

test "a failed worker in a branch joins its sibling without starting the source or flushing" {
    var backend: std.Io.Threaded = .init(std.testing.allocator, .{ .concurrent_limit = .limited(1) });
    defer backend.deinit();
    const Probe = struct {
        started: bool = false,
        exited: std.Io.Event = .unset,

        fn source(probe: *@This(), _: anytype) !void {
            probe.started = true;
        }

        // Observe the worker returning even when it never received an item.
        pub const parallel = false;
        pub fn Output(In: type, _: type) type {
            return In;
        }
        pub fn run(env: anytype, up: anytype, out: anytype) !void {
            defer env.get(*@This()).exited.set(env.get(std.Io));
            try up.run(env, out);
        }
    };
    var probe: Probe = .{};
    var v: u64 = 0;
    const path = z.concurrent(1, .{ z.Pipe.init(Probe), z.fold(7, add) });
    const p = z.pipe(.{ z.branch(.{ path, path }), z.forEach(sum) });
    try std.testing.expectError(error.ConcurrencyUnavailable, p.run(z.fromProducer(u64, Probe.source), .{ backend.io(), &v, &probe }));
    try std.testing.expect(!probe.started);
    try std.testing.expect(probe.exited.isSet());
    try eq(0, v);
}

test "worker startup failure releases the injected seed" {
    var backend: std.Io.Threaded = .init(std.testing.allocator, .{ .concurrent_limit = .limited(1) });
    defer backend.deinit();
    const Probe = struct {
        fn source(started: *bool, _: anytype) !void {
            started.* = true;
        }
    };
    var started = false;
    var s = State{};
    const seed = z.resource(u64, State.open, State.close);
    var v: u64 = 0;
    const p = z.pipe(.{ z.concurrent(2, z.fold(u64, add)), z.forEach(sum) });
    const result: error{ Canceled, ConcurrencyUnavailable, NoState }!void = p.run(z.fromProducer(u64, Probe.source), .{ backend.io(), &started, &s, seed, &v });
    try std.testing.expectError(error.ConcurrencyUnavailable, result);
    try std.testing.expect(!started);
    try eq(0, v);
    try eq(1, s.opens);
    try eq(1, s.closes);
}
const State = struct {
    opens: usize = 0,
    closes: usize = 0,
    fail: bool = false,
    fn open(s: *State) error{NoState}!u64 {
        if (s.fail) return error.NoState;
        s.opens += 1;
        return 2;
    }
    fn close(s: *State, _: *u64) void {
        s.closes += 1;
    }
};
test "workers copy their own initial state from one acquired seed" {
    const seed = z.resource(u64, State.open, State.close);
    const p = z.pipe(.{ z.concurrent(4, z.fold(u64, add)), z.forEach(sum) });
    var s = State{ .fail = true };
    var v: u64 = 0;
    try std.testing.expectError(error.NoState, p.run(z.fromSlice(&data), .{ io, &s, &v, seed }));
    try eq(0, s.closes);
    s = .{};
    try p.run(z.fromSlice(&data), .{ io, &s, &v, seed });
    try eq(1, s.opens);
    try eq(1, s.closes);
    try eq(29, v);
}

const Full = struct {
    ready: std.Io.Event = .unset,
    fn emit(clock: std.Io, f: *Full, w: *Wake, out: anytype) !void {
        defer w.returned.set(clock);
        var i: usize = 0;
        while (true) : (i += 1) {
            if (i == 2) f.ready.set(clock);
            out.push(.{ .item = 1 });
            if (out.stopped()) return;
        }
    }
    fn waitForFill(clock: std.Io, f: *Full, x: u64) u64 {
        f.ready.waitTimeout(clock, deadline) catch @panic("producer did not fill queue");
        return x;
    }
};
test "a downstream limit wakes a blocked writer before final emission" {
    var w = Wake{};
    var f = Full{};
    var v: u64 = 0;
    const p = z.pipe(.{ z.queue(1), z.map(Full.waitForFill), z.take(1), z.fold(0, add), z.map(Wake.awaitSource), z.forEach(sum) });
    try p.run(z.fromProducer(u64, Full.emit), .{ io, &w, &f, &v });
    try eq(1, v);
    try std.testing.expect(!w.missed.load(.acquire));
}

const Result = error{Bad}!u64;
fn parse(v: u64) Result {
    if (v == 2) return error.Bad;
    return v;
}
fn resolve(v: Result) u64 {
    return v catch 100;
}
test "error unions travel as queue items and through workers" {
    var v: u64 = 0;
    const p = z.pipe(.{ z.map(parse), z.queue(2), z.concurrent(2, z.map(resolve)), z.forEach(sum) });
    try p.run(z.fromSlice(&data), .{ io, &v });
    try eq(119, v);
}

fn failSource(out: anytype) !void {
    out.push(.{ .item = 2 });
    return error.SourceFailure;
}
test "source error skips queue flush and releases the seed" {
    const seed = z.resource(u64, State.open, State.close);
    const p = z.pipe(.{ z.concurrent(3, z.fold(u64, add)), z.forEach(sum) });
    var s = State{};
    var v: u64 = 0;
    const result: error{ Canceled, ConcurrencyUnavailable, NoState, SourceFailure }!void = p.run(z.fromProducer(u64, failSource), .{ io, &s, &v, seed });
    try std.testing.expectError(error.SourceFailure, result);
    try eq(1, s.closes);
    try eq(0, v);
}
test "a failing queued source keeps its error when it cancels the run" {
    const Source = struct {
        fn emit(token: *z.Cancellation, out: anytype) error{SourceFailure}!void {
            out.push(.{ .item = 1 });
            token.cancel(io);
            return error.SourceFailure;
        }
    };
    var token = z.Cancellation{};
    const p = z.pipe(.{ z.queue(1), z.drain() });
    try std.testing.expectError(error.SourceFailure, p.run(z.fromProducer(u64, Source.emit), .{ io, &token }));
}

test "unmatched queued path still emits its seed and joins only once" {
    var log = Log{};
    const r = z.route(.{ z.when(even, .{ z.queue(2), z.fold(7, add) }), z.otherwise(z.map(inc)) });
    const p = z.pipe(.{ r, z.fold(0, add), z.forEach(Log.record) });
    try p.run(z.fromSlice(&[_]u64{ 1, 3, 5 }), .{ io, &log });
    try std.testing.expectEqualSlices(u64, &.{19}, log.items[0..log.n]);
}
test "an ordinary early stop never cancels the caller's token" {
    var cancel = z.Cancellation{};
    var v: u64 = 0;
    const p = z.pipe(.{ z.queue(1), z.take(1), z.forEach(sum) });
    for (0..2) |_| try p.run(z.fromProducer(u64, endless), .{ io, &cancel, &v });
    try std.testing.expect(!cancel.isCanceled());
    try eq(2, v);
}

test "a limit after rejoining wakes a blocked path before its final fold" {
    var w = Wake{};
    var f = Full{};
    var v: u64 = 0;
    const path = z.pipe(.{ z.queue(1), z.map(Full.waitForFill) });
    const p = z.pipe(.{ z.branch(.{ path, path }), z.take(1), z.fold(0, add), z.map(Wake.awaitSource), z.forEach(sum) });
    try p.run(z.fromProducer(u64, Full.emit), .{ io, &w, &f, &v });
    try eq(1, v);
    try std.testing.expect(!w.missed.load(.acquire));
}

test "a limit before queued branch stages lets accepted items drain" {
    var v: u64 = 0;
    const path = z.pipe(.{ z.take(2), z.queue(2), z.map(inc), z.queue(2) });
    const p = z.pipe(.{ z.branch(.{ path, z.take(1) }), z.forEach(sum) });
    try p.run(z.fromProducer(u64, endless), .{ io, &v });
    try eq(5, v);
}

test "an explicit end on a full queue reaches the operator after the buffered items" {
    const Producer = struct {
        closed: std.Io.Event = .unset,

        fn run(self: *@This(), out: anytype) !void {
            for (data[0..3]) |v| out.push(.{ .item = v });
            out.push(.end);
            self.closed.set(io);
        }
    };
    const total: z.Pipe = .init(struct {
        pub const initial: u64 = 0;

        pub fn push(ctx: anytype, step: z.Step(u64)) void {
            switch (step) {
                .item => |v| {
                    if (v == 1) ctx.env.get(*Producer).closed.waitTimeout(io, deadline) catch @panic("end blocked on a full queue");
                    ctx.state += v;
                },
                .end => {
                    ctx.emit(.{ .item = ctx.state });
                    ctx.emit(.end);
                },
            }
        }
    });
    var producer = Producer{};
    var log = Log{};
    const p = z.pipe(.{ z.queue(2), total, z.forEach(Log.record) });
    try p.run(z.fromProducer(u64, Producer.run), .{ io, &producer, &log });
    try std.testing.expectEqualSlices(u64, &.{6}, log.items[0..log.n]);
}

test "skip works on either side of a queue" {
    const app = z.pipe(.{ z.skip(1), z.queue(1), z.skip(2), z.forEach(Log.record) });
    var log: Log = .{};
    try app.run(z.fromSlice(&data), .{ io, &log });
    try std.testing.expectEqualSlices(u64, data[3..], log.items[0..log.n]);
}
