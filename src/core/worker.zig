//! Bounded work sharing. The caller joins all tasks before releasing any resources.
const std = @import("std");
const Io = std.Io;
const atomic = std.atomic.Value;
const composition = @import("pipe.zig");
const Cancellation = @import("source.zig").Cancellation;
const Pipe = composition.Pipe;
const Step = composition.Step;

/// A queue drains directly into the continuation. A pool runs a fresh
/// child pipe on each reader and joins its outputs.
pub fn worker(comptime capacity: usize, comptime count: usize, comptime body: ?Pipe) Pipe {
    return .init(struct {
        pub const parallel = true;

        pub fn Output(In: type, Env: type) type {
            return if (body) |child| child.implementation.Output(In, Env) else In;
        }

        pub fn run(env: anytype, up: anytype, out: anytype) !void {
            const In = @TypeOf(up.*).Item;
            if (@sizeOf(In) == 0) @compileError("queue and concurrent need nonempty input items");
            var channel: Channel(In, @TypeOf(env.*), @TypeOf(out)) = undefined;
            defer out.demand.stop();
            // init fills every field needed by cancel before launching any worker.
            errdefer channel.cancel();
            try channel.init(env, out);
            try up.run(env, &channel);
            try channel.wait();
            if (body != null and Output(In, @TypeOf(env.*)) != void and !out.stopped()) out.push(.end);
        }

        fn Channel(In: type, Env: type, Out: type) type {
            // One end accepts pushes. The other is an ordinary source.
            const T = Output(In, Env);
            return struct {
                pub const Item = In;
                buffer: [capacity]In = undefined,
                input: [1]Demand,
                group: Io.Group = .init,
                queue: Io.Queue(In),
                demand: *Demand,
                closed: atomic(bool) = .init(false),
                finished: Io.Semaphore = .{},
                join: if (body != null) Join(count) else void = undefined,

                // Both the queue and the workers borrow fields of this
                // channel until the group has been joined.
                fn init(c: *@This(), env: *const Env, down: Out) !void {
                    const io = env.get(Io);
                    c.* = .{
                        .input = .{.{ .io = io }},
                        .demand = &c.input[0],
                        .queue = .init(&c.buffer),
                    };
                    down.demand.queue = &c.queue.type_erased;
                    down.demand.upstream = &c.input;
                    if (body != null) {
                        c.join = .init(down.demand);
                        for (&c.join.paths) |*lane| lane.last = &c.join.last;
                    }

                    for (0..count) |i| try c.group.concurrent(io, drain, .{ c, env, down, i });
                }

                fn cancel(c: *@This()) void {
                    // A handler may catch cancellation. Stop further reads first.
                    const io = c.demand.io;
                    c.closed.store(true, .release);
                    c.queue.close(io);
                    c.group.cancel(io);
                }

                fn wait(c: *@This()) !void {
                    const io = c.demand.io;
                    c.queue.close(io);
                    // Wait cancellably so cancel() can close the channel before
                    // the group delivers cancellation to a running handler.
                    for (0..count) |_| try c.finished.wait(io);
                    try c.group.await(io);
                }

                pub fn stopped(c: *@This()) bool {
                    return c.closed.load(.acquire);
                }

                pub fn push(c: *@This(), step: Step(In)) void {
                    const io = c.demand.io;
                    switch (step) {
                        // Closing rejects more writes. The reader drains buffered items first.
                        .end => c.queue.close(io),
                        .item => |v| c.queue.putOne(io, v) catch |err| {
                            c.closed.store(true, .release);
                            if (err == error.Canceled) io.recancel();
                        },
                    }
                }

                fn drain(c: *@This(), e: *const Env, down: Out, i: usize) Io.Cancelable!void {
                    defer c.finished.post(c.demand.io);
                    const dest = if (body != null) path(T, &c.join, i, down) else down;
                    defer dest.demand.stop();
                    return if (body) |child| child.implementation.run(e, c, dest) else c.run(e, dest);
                }

                pub fn run(c: *@This(), _: anytype, receiver: anytype) Io.Cancelable!void {
                    while (!c.stopped()) {
                        const v = c.queue.getOne(c.demand.io) catch |err| switch (err) {
                            error.Canceled => return error.Canceled,
                            error.Closed => {
                                if (!c.stopped()) receiver.push(.end);
                                return;
                            },
                        };
                        if (c.stopped() or receiver.stopped()) return;
                        receiver.push(.{ .item = v });
                        if (receiver.stopped()) return;
                    }
                }
            };
        }
    });
}

/// Branches and concurrent workers both serialize values at their shared
/// output. The last path to stop taking input wakes the producer.
pub fn Join(comptime n: usize) type {
    return struct {
        const Self = @This();
        lock: Io.Mutex = .init,
        stopped: atomic(bool) = .init(false),
        paths: [n]Demand,
        last: Demand.Last,

        pub fn init(input: *Demand) Self {
            return .{
                .paths = @splat(.{ .io = input.io }),
                .last = .{ .remaining = .init(n), .input = input },
            };
        }

        // Count demand at the input. A path that stops accepting items
        // can still have queued work to deliver at its output.
        pub fn connect(s: *Self, inputs: anytype) *Demand {
            inline for (inputs) |input| input.demand.last = &s.last;
            return s.last.input;
        }
    };
}

// Each child forwards values and consumes its own end. Synchronous paths
// share the destination directly. Parallel paths share a lock as well.
pub fn path(T: type, join: anytype, i: usize, out: anytype) Path(T, @TypeOf(join), @TypeOf(out)) {
    return .{
        .shared = join,
        .demand = if (@TypeOf(join) == void) {} else &join.paths[i],
        .out = out,
    };
}

fn Path(T: type, Shared: type, Down: type) type {
    const parallel = Shared != void;
    return struct {
        shared: Shared,
        demand: if (parallel) *Demand else void,
        out: Down,

        pub fn stopped(p: @This()) bool {
            if (parallel) return p.shared.stopped.load(.acquire);
            return T != void and p.out.stopped();
        }

        pub fn push(p: @This(), step: Step(T)) void {
            if (step == .end) {
                if (parallel) p.demand.stop();
                return;
            }
            if (!parallel) return p.out.push(step);
            const io = p.demand.io;
            p.shared.lock.lock(io) catch return io.recancel();
            defer p.shared.lock.unlock(io);
            if (p.stopped()) return;
            p.out.push(step);
            if (p.out.stopped()) {
                p.shared.stopped.store(true, .release);
                p.out.demand.stop();
            }
        }
    };
}

/// Values travel down a connection. A stop travels back up, even while
/// a producer is blocked on a full queue or waiting for more input.
pub const Demand = struct {
    const Last = struct { remaining: atomic(usize), input: *Demand };

    io: Io,
    done: Io.Event = .unset,
    lock: Io.Mutex = .init,
    queue: ?*Io.TypeErasedQueue = null,
    upstream: []Demand = &.{},
    last: ?*Last = null,

    // The owner also calls stop before its queue or paths leave scope.
    // Taking the same lock lets an in-flight stop finish first.
    pub fn stop(d: *Demand) void {
        d.lock.lockUncancelable(d.io);
        defer d.lock.unlock(d.io);
        if (d.done.isSet()) return;
        d.done.set(d.io);
        if (d.queue) |q| q.close(d.io);
        for (d.upstream) |*input| input.stop();
        if (d.last) |last| if (last.remaining.fetchSub(1, .acq_rel) == 1) last.input.stop();
    }
};

// The source runs on the caller unless it has to race a cancellation token.
pub fn run(Program: type, env: anytype, up: anytype) !void {
    const Root = struct {
        demand: if (Program.parallel) *Demand else void,

        pub fn stopped(_: @This()) bool {
            return false;
        }

        fn start(e: @TypeOf(env), source: @TypeOf(up), out: @This()) @TypeOf(Program.run(e, source, out)) {
            return Program.run(e, source, out);
        }
    };
    if (!Program.parallel) return Program.run(env, up, Root{ .demand = {} });

    const Env = @TypeOf(env.*);
    if (comptime !Env.has(Io)) @compileError("queue and concurrent need std.Io in run dependencies");
    const io = env.get(Io);
    var demand = Demand{ .io = io };
    const root = Root{ .demand = &demand };
    if (comptime !Env.has(*Cancellation)) {
        try Program.run(env, up, root);
        return io.checkCancel();
    }

    const Result = @TypeOf(Program.run(env, up, root));
    const Outcome = union(enum) { ran: Result, canceled: Io.Cancelable!void };
    var results: [2]Outcome = undefined;
    var select = Io.Select(Outcome).init(io, &results);
    defer select.cancelDiscard();
    try select.concurrent(.canceled, Cancellation.wait, .{ env.get(*Cancellation), io });
    try select.concurrent(.ran, Root.start, .{ env, up, root });
    switch (try select.await()) {
        .ran => |result| try result,
        .canceled => {
            // Keep a source error even when the token fired first.
            if (select.cancel()) |last| try last.ran;
            return error.Canceled;
        },
    }
    try io.checkCancel();
}
