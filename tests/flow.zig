//! Pipes with tasks, as invariants over shapes: every shape of pipe is run
//! with its input running out, with what follows it being done, and with a
//! failure inside it, after it and before it. A new shape goes into
//! `shapes`, not into a test of its own.
//!
//! Nothing here waits a length of time. Each case is repeated, since tasks
//! take their turns differently from run to run.
const std = @import("std");
const Io = std.Io;
const z = @import("zrx");
const support = @import("support.zig");
const Log = support.Log;
const Count = support.Count;
const store = support.store;
const count = support.count;
const add = support.add;
const even = support.even;
const pass = support.pass;

const io = std.testing.io;
const rounds = 25;

/// Where a shape fails, if it does.
const Trip = struct { at: u32 = std.math.maxInt(u32) };
fn trip(where: Trip, item: u32) error{Tripped}!u32 {
    if (item == where.at) return error.Tripped;
    return item;
}

/// Where the pipe after a shape fails.
const After = struct { at: u32 = std.math.maxInt(u32) };
fn tripAfter(where: After, item: u32) error{TrippedAfter}!u32 {
    if (item == where.at) return error.TrippedAfter;
    return item;
}

const inner = z.pipe(.{ z.map(trip), support.raise });

/// Every shape emits each item it is given `copies` times, unchanged.
const shapes = .{
    .{ .name = "inline", .copies = 1, .pipe = z.pipe(.{inner}) },
    .{ .name = "queue", .copies = 1, .pipe = z.queue(2, .{inner}) },
    .{ .name = "concurrent", .copies = 1, .pipe = z.concurrent(3, .{inner}) },
    .{ .name = "queue after queue", .copies = 1, .pipe = z.pipe(.{ z.queue(1, .{inner}), z.queue(2, .{z.map(pass)}) }) },
    .{ .name = "queue in queue", .copies = 1, .pipe = z.queue(1, .{ z.queue(1, .{inner}), z.map(pass) }) },
    .{ .name = "concurrent in queue", .copies = 1, .pipe = z.queue(1, .{z.concurrent(2, .{inner})}) },
    .{ .name = "queue in concurrent", .copies = 1, .pipe = z.concurrent(2, .{z.queue(1, .{inner})}) },
    .{ .name = "branch", .copies = 2, .pipe = z.branch(.{ inner, inner }) },
    .{ .name = "branch of a queue and a pipe", .copies = 2, .pipe = z.branch(.{ z.queue(1, .{inner}), inner }) },
    .{ .name = "branch of queues", .copies = 2, .pipe = z.branch(.{ z.queue(1, .{inner}), z.queue(2, .{inner}) }) },
    .{ .name = "branch of concurrent", .copies = 2, .pipe = z.branch(.{ z.concurrent(2, .{inner}), z.concurrent(3, .{inner}) }) },
    .{ .name = "branch with a queued sink", .copies = 1, .pipe = z.branch(.{ z.queue(1, .{ z.map(pass), z.drain() }), inner }) },
    .{ .name = "branch in concurrent", .copies = 2, .pipe = z.concurrent(2, .{z.branch(.{ z.queue(1, .{inner}), inner })}) },
    .{ .name = "branch after branch", .copies = 4, .pipe = z.pipe(.{ z.branch(.{ z.queue(1, .{inner}), inner }), z.branch(.{ z.map(pass), z.queue(1, .{z.map(pass)}) }) }) },
    .{ .name = "route", .copies = 1, .pipe = z.route(.{ z.when(even, z.queue(1, .{inner})), z.otherwise(.{inner}) }) },
    .{ .name = "route of queues", .copies = 1, .pipe = z.route(.{ z.when(even, z.queue(1, .{inner})), z.otherwise(z.concurrent(2, .{inner})) }) },
};

const items = blk: {
    var list: [40]u32 = undefined;
    for (&list, 1..) |*item, i| item.* = i;
    break :blk list;
};
const sum = 40 * 41 / 2;

/// Counts up from 1 until nobody wants more.
const Endless = struct {
    pub const Item = u32;

    pub fn run(_: *const Endless, ctx: anytype) !void {
        var next: u32 = 1;
        while (try ctx.push(next) == .more) next += 1;
    }
};

/// For a fold over a source that does not end: how far the source gets
/// before it is told to stop is up to the tasks, the sum must not be.
fn addWrapping(total: u32, item: u32) u32 {
    return total +% item;
}

/// Pushes ten items and fails.
fn failing(out: anytype) !void {
    for (items[0..10]) |item| if (try out.push(item) == .done) return;
    return error.SourceFailed;
}

test "input that runs out: every item arrives and the end arrives once" {
    inline for (shapes) |shape| for (0..rounds) |_| {
        errdefer std.debug.print("shape: {s}\n", .{shape.name});
        var log: Log = .{};
        const total = z.pipe(.{ shape.pipe, z.fold(@as(u32, 0), add), z.forEach(store) });
        try total.run(z.fromSlice(&items), .{ io, &log, Trip{} });
        try log.expect(&.{shape.copies * sum});
    };
}

test "input that runs out, from sources on tasks of their own" {
    inline for (shapes) |shape| for (0..rounds) |_| {
        errdefer std.debug.print("shape: {s}\n", .{shape.name});
        var log: Log = .{};
        const total = z.pipe(.{ shape.pipe, z.fold(@as(u32, 0), add), z.forEach(store) });
        const halves = z.merge(.{ z.fromSlice(items[0..17]), z.fromSlice(items[17..]) });
        try total.run(halves, .{ io, &log, Trip{} });
        try log.expect(&.{shape.copies * sum});
    };
}

test "every item arrives, not only their sum" {
    inline for (shapes) |shape| for (0..rounds) |_| {
        errdefer std.debug.print("shape: {s}\n", .{shape.name});
        var log: Log = .{};
        const all = z.pipe(.{ shape.pipe, z.forEach(store) });
        try all.run(z.fromSlice(items[0..20]), .{ io, &log, Trip{} });
        var expected: [80]u32 = undefined;
        for (0..shape.copies) |copy| @memcpy(expected[copy * 20 ..][0..20], items[0..20]);
        try log.expectUnordered(expected[0 .. shape.copies * 20]);
    };
}

test "what follows is done: it gets no more, and an endless source returns" {
    inline for (shapes) |shape| for (0..rounds) |_| {
        errdefer std.debug.print("shape: {s}\n", .{shape.name});
        var log: Log = .{};
        const some = z.pipe(.{ shape.pipe, z.take(7), z.forEach(store) });
        try some.run(Endless{}, .{ io, &log, Trip{} });
        try std.testing.expectEqual(7, log.len);
    };
}

test "what follows is done, with sources on tasks of their own" {
    inline for (shapes) |shape| for (0..rounds) |_| {
        errdefer std.debug.print("shape: {s}\n", .{shape.name});
        var log: Log = .{};
        const some = z.pipe(.{ shape.pipe, z.take(7), z.forEach(store) });
        try some.run(z.merge(.{ Endless{}, Endless{} }), .{ io, &log, Trip{} });
        try std.testing.expectEqual(7, log.len);
    };
}

test "the shape is done: an endless source returns and the end still arrives" {
    inline for (shapes) |shape| for (0..rounds) |_| {
        errdefer std.debug.print("shape: {s}\n", .{shape.name});
        var log: Log = .{};
        var ends: Count = .{};
        const few = z.pipe(.{ z.queue(1, .{ z.take(5), shape.pipe }), z.fold(@as(u32, 0), add), z.tap(count), z.forEach(store) });
        try few.run(Endless{}, .{ io, &log, &ends, Trip{} });
        try log.expect(&.{shape.copies * 15});
        try std.testing.expectEqual(1, ends.get());
    };
}

test "a failure inside is the run's, and the end does not arrive" {
    inline for (shapes) |shape| for (0..rounds) |_| {
        errdefer std.debug.print("shape: {s}\n", .{shape.name});
        var log: Log = .{};
        const total = z.pipe(.{ shape.pipe, z.fold(@as(u32, 0), add), z.forEach(store) });
        try std.testing.expectError(error.Tripped, total.run(z.fromSlice(&items), .{ io, &log, Trip{ .at = 5 } }));
        try log.expect(&.{});
    };
}

test "a failure inside stops a source that never ends and never waits" {
    inline for (shapes) |shape| for (0..rounds) |_| {
        errdefer std.debug.print("shape: {s}\n", .{shape.name});
        var log: Log = .{};
        const total = z.pipe(.{ shape.pipe, z.fold(@as(u32, 0), addWrapping), z.forEach(store) });
        try std.testing.expectError(error.Tripped, total.run(Endless{}, .{ io, &log, Trip{ .at = 30 } }));
        try log.expect(&.{});
    };
}

test "a failure of one source stops another that never ends and never waits" {
    inline for (shapes) |shape| for (0..rounds) |_| {
        errdefer std.debug.print("shape: {s}\n", .{shape.name});
        var log: Log = .{};
        const total = z.pipe(.{ shape.pipe, z.fold(@as(u32, 0), addWrapping), z.forEach(store) });
        const sources = z.merge(.{ Endless{}, z.fromProducer(u32, failing) });
        try std.testing.expectError(error.SourceFailed, total.run(sources, .{ io, &log, Trip{} }));
        try log.expect(&.{});
    };
}

test "a failure after it is the run's" {
    inline for (shapes) |shape| for (0..rounds) |_| {
        errdefer std.debug.print("shape: {s}\n", .{shape.name});
        var log: Log = .{};
        const total = z.pipe(.{ shape.pipe, z.map(tripAfter), support.raise, z.fold(@as(u32, 0), add), z.forEach(store) });
        try std.testing.expectError(error.TrippedAfter, total.run(z.fromSlice(&items), .{ io, &log, Trip{}, After{ .at = 5 } }));
        try log.expect(&.{});
    };
}

test "a failure of the source is the run's, and the end does not arrive" {
    inline for (shapes) |shape| for (0..rounds) |_| {
        errdefer std.debug.print("shape: {s}\n", .{shape.name});
        var log: Log = .{};
        const total = z.pipe(.{ shape.pipe, z.fold(@as(u32, 0), add), z.forEach(store) });
        try std.testing.expectError(error.SourceFailed, total.run(z.fromProducer(u32, failing), .{ io, &log, Trip{} }));
        try log.expect(&.{});
    };
}

test "a failure of one source among several is the run's" {
    inline for (shapes) |shape| for (0..rounds) |_| {
        errdefer std.debug.print("shape: {s}\n", .{shape.name});
        var log: Log = .{};
        const total = z.pipe(.{ shape.pipe, z.fold(@as(u32, 0), add), z.forEach(store) });
        const sources = z.merge(.{ z.fromSlice(&items), z.fromProducer(u32, failing) });
        try std.testing.expectError(error.SourceFailed, total.run(sources, .{ io, &log, Trip{} }));
        try log.expect(&.{});
    };
}

// --- moving a path onto a task ---------------------------------------------------

test "a path emits the same on a task as inline" {
    const first = .{ z.take(2), z.fold(@as(u32, 0), add) };
    inline for (.{ z.pipe(first), z.queue(1, first), z.concurrent(1, first) }) |path| for (0..rounds) |_| {
        var log: Log = .{};
        const p = z.pipe(.{ z.branch(.{ path, z.skip(2) }), z.forEach(store) });
        try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4 }), .{ io, &log });
        try log.expectUnordered(&.{ 3, 3, 4 });
    };
}

test "each worker has state of its own, and a fold after them has one" {
    for (0..rounds) |_| {
        var log: Log = .{};
        const p = z.pipe(.{ z.concurrent(3, .{z.fold(@as(u32, 0), add)}), z.scan(@as(u32, 0), add), z.forEach(store) });
        try p.run(z.fromSlice(&items), .{ io, &log });
        try std.testing.expectEqual(3, log.len);
        try std.testing.expectEqual(sum, log.items[2]);
    }
}

// --- a source that waits ---------------------------------------------------------

const Woke = struct { by_stop: bool = false };

/// Pushes two items and then waits, far longer than any test, to be told
/// that nobody wants more. A pipe put to it has to be done after those two
/// whichever task takes them: a worker that was given none still wants one.
fn twoThenWait(task_io: Io, stop: z.Stop, woke: *Woke, out: anytype) !void {
    _ = try out.push(1);
    _ = try out.push(2);
    try stop.wait(task_io);
    woke.by_stop = true;
}

fn onlyWait(task_io: Io, stop: z.Stop, woke: *Woke, out: anytype) !void {
    _ = &out;
    try stop.wait(task_io);
    woke.by_stop = true;
}

test "a source that waits is told when a task is done with its input" {
    inline for (.{
        z.queue(1, .{z.take(2)}),
        z.concurrent(1, .{z.take(2)}),
        z.pipe(.{ z.queue(1, .{z.map(pass)}), z.take(2) }),
        z.branch(.{ z.queue(1, .{z.take(2)}), z.queue(1, .{z.take(1)}) }),
        z.branch(.{ z.queue(1, .{z.take(2)}), z.take(1) }),
        z.pipe(.{ z.branch(.{ z.queue(1, .{z.map(pass)}), z.map(pass) }), z.take(3) }),
    }) |shape| for (0..rounds) |_| {
        var log: Log = .{};
        var woke: Woke = .{};
        const p = z.pipe(.{ shape, z.forEach(store) });
        try p.run(z.fromProducer(u32, twoThenWait), .{ io, &log, &woke });
        try std.testing.expect(woke.by_stop);
    };
}

fn notTwo(item: u32) bool {
    return item != 2;
}

test "a source that waits is told when workers are done in different ways" {
    // `meet` gives each worker one of the two items. The worker with 1 is
    // done when the task behind its queue is, and the worker with 2 when
    // `takeWhile` says so.
    for (0..rounds) |_| {
        var log: Log = .{};
        var woke: Woke = .{};
        var pace: Pace = .{};
        const p = z.pipe(.{
            z.concurrent(2, .{ z.map(meet), support.raise, z.takeWhile(notTwo), z.queue(1, .{z.take(1)}) }),
            z.forEach(store),
        });
        try p.run(z.fromProducer(u32, twoThenWait), .{ io, &log, &woke, &pace });
        try std.testing.expect(woke.by_stop);
        try log.expect(&.{1});
    }
}

/// What the source was answered for its one item.
const Answer = struct { flow: ?z.Flow = null };

fn oneAndAnswer(answer: *Answer, out: anytype) !void {
    answer.flow = try out.push(2);
}

test "a source is answered done when the last value of a case was all that was wanted" {
    // The case is done with the item and emits its sum at once, which is
    // the one item `take` wanted. A source that pushes nothing more can
    // learn that only from the answer: with every path inline nothing
    // else tells it.
    const folds = z.when(even, .{ z.take(1), z.fold(@as(u32, 0), add) });
    inline for (.{
        z.pipe(.{ z.route(.{ folds, z.otherwise(.{z.map(pass)}) }), z.take(1) }),
        z.pipe(.{ z.route(.{ folds, z.otherwise(.{z.map(pass)}) }), z.take(1), z.queue(1, .{z.map(pass)}) }),
        z.pipe(.{ z.route(.{ folds, z.otherwise(.{z.queue(1, .{z.map(pass)})}) }), z.take(1) }),
        z.pipe(.{ z.branch(.{ .{ z.take(1), z.fold(@as(u32, 0), add) }, z.filter(even) }), z.take(1) }),
    }) |shape| for (0..rounds) |_| {
        var log: Log = .{};
        var answer: Answer = .{};
        const p = z.pipe(.{ shape, z.forEach(store) });
        try p.run(z.fromProducer(u32, oneAndAnswer), .{ io, &log, &answer });
        try std.testing.expectEqual(z.Flow.done, answer.flow.?);
        try log.expect(&.{2});
    };
}

test "a source that waits is told when the pipe is done with another source" {
    for (0..rounds) |_| {
        var log: Log = .{};
        var woke: Woke = .{};
        const p = z.pipe(.{ z.take(2), z.forEach(store) });
        const sources = z.merge(.{ z.fromSlice(&items), z.fromProducer(u32, onlyWait) });
        try p.run(sources, .{ io, &log, &woke });
        try log.expect(&.{ 1, 2 });
        try std.testing.expect(woke.by_stop);
    }
}

// --- the caller's cancellation ---------------------------------------------------

const Started = struct {
    event: Io.Event = .unset,
    active: std.atomic.Value(u32) = .init(0),
    released: u32 = 0,

    fn seed() u32 {
        return 0;
    }

    fn release(self: *Started, _: *u32) void {
        std.debug.assert(self.active.load(.acquire) == 0);
        self.released += 1;
    }
};

fn waitForever(task_io: Io, stop: z.Stop, started: *Started, out: anytype) !void {
    _ = try out.push(1);
    started.event.set(task_io);
    try stop.wait(task_io);
}

fn runUntilCancelled(started: *Started, log: *Log) !void {
    const p = z.pipe(.{ z.queue(1, .{z.map(pass)}), z.concurrent(2, .{z.map(pass)}), z.forEach(store) });
    return p.run(z.fromProducer(u32, waitForever), .{ io, started, log });
}

test "a run that is cancelled returns error.Canceled with its tasks joined" {
    for (0..rounds) |_| {
        var started: Started = .{};
        var log: Log = .{};
        var run = try io.concurrent(runUntilCancelled, .{ &started, &log });
        try started.event.wait(io);
        try std.testing.expectError(error.Canceled, run.cancel(io));
    }
}

fn pauseWorker(task_io: Io, started: *Started, _: u32) !void {
    _ = started.active.fetchAdd(1, .acq_rel);
    defer _ = started.active.fetchSub(1, .acq_rel);
    started.event.set(task_io);
    var never: Io.Event = .unset;
    try never.wait(task_io);
}

fn runBlockedMerge(started: *Started) !void {
    const seed = z.resource(u32, Started.seed, Started.release);
    const p = z.pipe(.{ z.queue(1, z.map(pass)), z.concurrent(2, .{ z.scan(seed, addWrapping), z.map(pauseWorker), support.raise }), z.drain() });
    try p.run(z.merge(.{ Endless{}, Endless{} }), .{ io, started });
}

test "cancelling the first busy worker also releases blocked merged producers" {
    for (0..rounds) |_| {
        var started: Started = .{};
        var run = try io.concurrent(runBlockedMerge, .{&started});
        try started.event.wait(io);
        try std.testing.expectError(error.Canceled, run.cancel(io));
        try std.testing.expectEqual(2, started.released);
    }
}

// --- a failure, and a task that cannot be asked to cancel ------------------------

const Meeting = struct {
    /// Set once the other path is inside its handler.
    inside: Io.Event = .unset,
    /// Never set: waiting on it ends only by a request to cancel.
    never: Io.Event = .unset,
    swallowed: std.atomic.Value(bool) = .init(false),
};

/// Uses up the request to cancel, as a `std.Io.Writer` does when it
/// reports one as a failed write, and goes on.
fn swallow(task_io: Io, meeting: *Meeting, item: u32) u32 {
    meeting.inside.set(task_io);
    meeting.never.wait(task_io) catch meeting.swallowed.store(true, .release);
    return item;
}

fn failOnceBoth(task_io: Io, meeting: *Meeting, item: u32) !u32 {
    try meeting.inside.wait(task_io);
    if (item == 1) return error.Tripped;
    return item;
}

test "a task that has used up its request to cancel is still not waited for" {
    for (0..rounds) |_| {
        var meeting: Meeting = .{};
        var log: Log = .{};
        const p = z.pipe(.{
            z.branch(.{
                z.queue(4, .{z.map(swallow)}),
                z.queue(4, .{ z.map(failOnceBoth), support.raise }),
            }),
            z.forEach(store),
        });
        try std.testing.expectError(error.Tripped, p.run(z.fromSlice(items[0..3]), .{ io, &meeting, &log }));
        try std.testing.expect(meeting.swallowed.load(.acquire));
    }
}

// --- an Io that cannot start a task ----------------------------------------------

test "an Io that starts no task fails the run before anything is pushed" {
    var single: Io.Threaded = .init_single_threaded;
    var log: Log = .{};
    var seen: Count = .{};
    const p = z.pipe(.{ z.tap(count), z.queue(1, .{z.map(pass)}), z.forEach(store) });
    try std.testing.expectError(error.ConcurrencyUnavailable, p.run(z.fromSlice(&items), .{ single.io(), &log, &seen }));
    try std.testing.expectEqual(0, seen.get());
    try log.expect(&.{});
}

test "an Io that starts too few tasks fails the run, and what it started is joined" {
    var limited: Io.Threaded = .init(std.heap.smp_allocator, .{ .concurrent_limit = .limited(2) });
    defer limited.deinit();
    for (0..rounds) |_| {
        var log: Log = .{};
        const p = z.pipe(.{ z.queue(1, .{z.map(pass)}), z.concurrent(3, .{z.map(pass)}), z.forEach(store) });
        try std.testing.expectError(error.ConcurrencyUnavailable, p.run(z.fromSlice(&items), .{ limited.io(), &log }));
        try log.expect(&.{});
    }
}

// --- what a failure leaves undone ------------------------------------------------

/// Pushes one item and returns when it is told that nobody wants more.
fn oneThenWait(task_io: Io, stop: z.Stop, out: anytype) !void {
    _ = try out.push(1);
    try stop.wait(task_io);
}

test "after a failure the end does not arrive on a path that did not fail" {
    for (0..rounds) |_| {
        var log: Log = .{};
        const p = z.branch(.{
            z.queue(1, .{ inner, z.drain() }),
            .{ z.fold(@as(u32, 0), add), z.forEach(store) },
        });
        try std.testing.expectError(error.Tripped, p.run(z.fromProducer(u32, oneThenWait), .{ io, &log, Trip{ .at = 1 } }));
        try log.expect(&.{});
    }
}

// --- workers that are done one after the other -----------------------------------

const Pace = struct {
    /// How many workers are inside their first item.
    inside: std.atomic.Value(u32) = .init(0),
    both: Io.Event = .unset,
    /// Set when the sink has been given that many items.
    two: Io.Event = .unset,
    three: Io.Event = .unset,
    stored: u32 = 0,
};

/// Keeps the first two items in two workers until both are there.
fn meet(task_io: Io, pace: *Pace, item: u32) !u32 {
    if (item <= 2) {
        if (pace.inside.fetchAdd(1, .acq_rel) == 1) pace.both.set(task_io);
        try pace.both.wait(task_io);
    }
    return item;
}

fn storePaced(task_io: Io, pace: *Pace, log: *Log, item: u32) void {
    store(log, item);
    pace.stored += 1;
    if (pace.stored == 2) pace.two.set(task_io);
    if (pace.stored == 3) pace.three.set(task_io);
}

/// Pushes the third item when two have arrived, and the fourth when three have.
fn paced(task_io: Io, pace: *Pace, out: anytype) !void {
    _ = try out.push(1);
    _ = try out.push(2);
    try pace.two.wait(task_io);
    _ = try out.push(3);
    try pace.three.wait(task_io);
    _ = try out.push(4);
}

test "a worker that is done leaves the buffer open for the others" {
    for (0..rounds) |_| {
        var log: Log = .{};
        var pace: Pace = .{};
        const p = z.pipe(.{ z.concurrent(2, .{ z.map(meet), support.raise, z.take(2) }), z.forEach(storePaced) });
        try p.run(z.fromProducer(u32, paced), .{ io, &log, &pace });
        try log.expectUnordered(&.{ 1, 2, 3, 4 });
    }
}

fn block(task_io: Io, meeting: *Meeting, item: u32) !u32 {
    try meeting.never.wait(task_io);
    return item;
}

fn swallowThird(task_io: Io, meeting: *Meeting, item: u32) u32 {
    if (item == 3) return swallow(task_io, meeting, item);
    return item;
}

test "a handler that consumed cancellation cannot block on a full downstream queue" {
    // The first item is inside block, the second fills the only slot, and
    // the third triggers the other path's failure before it tries to push.
    for (0..rounds) |_| {
        var meeting: Meeting = .{};
        const p = z.branch(.{
            z.queue(4, .{ z.map(swallowThird), z.queue(1, .{ z.map(block), support.raise, z.drain() }) }),
            z.queue(4, .{ z.map(failOnceBoth), support.raise, z.drain() }),
        });
        try std.testing.expectError(error.Tripped, p.run(z.fromSlice(items[0..3]), .{ io, &meeting }));
        try std.testing.expect(meeting.swallowed.load(.acquire));
    }
}

test "queued and merged tasks preserve precise source and handler errors" {
    const p = z.pipe(.{ z.queue(1, inner), z.concurrent(2, .{ z.map(tripAfter), support.raise }), z.drain() });
    const src = z.merge(.{ z.fromSlice(&items), z.fromProducer(u32, failing) });
    const result: error{ ConcurrencyUnavailable, Canceled, Tripped, TrippedAfter, SourceFailed }!void = p.run(src, .{ io, Trip{}, After{} });
    try std.testing.expectError(error.SourceFailed, result);
}

test "failure while flushing a worker prevents the downstream fold from finishing" {
    const subtotal = z.fold(z.resource(u32, Started.seed, Started.release), add);
    inline for (.{ z.queue(1, subtotal), z.concurrent(2, subtotal) }) |workers| {
        var log: Log = .{};
        var state: Started = .{};
        const p = z.pipe(.{ workers, inner, z.fold(0, add), z.forEach(store) });
        try std.testing.expectError(error.Tripped, p.run(z.fromSlice(items[0..0]), .{ io, Trip{ .at = 0 }, &log, &state }));
        try log.expect(&.{});
        try std.testing.expectEqual(workers.metadata.get("workers"), state.released);
    }
}
