//! Bounded work sharing. The caller joins all tasks before releasing any resources.
const std = @import("std");
const Io = std.Io;
const atomic = std.atomic.Value;
const types = @import("utils.zig");
const core = @import("pipe.zig");
const Pipe = core.Pipe;

const Step = core.Step;

/// A bounded queue. The remaining pipe runs on its single worker.
pub fn queue(comptime capacity: usize) Pipe {
    if (capacity == 0) @compileError("queue needs a positive capacity");
    return pool(capacity, 1, null).withMetadata("name", "queue");
}

/// Each worker has its own synchronous pipe. Output is serialized, in completion order.
pub fn concurrent(comptime n: usize, comptime ops: anytype) Pipe {
    if (n == 0) @compileError("concurrent needs a positive worker count");
    const child = if (types.isTuple(@TypeOf(ops))) core.pipe(ops) else ops;
    if (child.implementation.parallel) @compileError("concurrent expects synchronous workers");
    return pool(n, n, child).withMetadata("name", "concurrent");
}

fn pool(comptime capacity: usize, comptime count: usize, comptime body: ?Pipe) Pipe {
    return .init(struct {
        pub const parallel = true;
        pub fn Output(In: type, Env: type) type {
            return if (body) |child| child.implementation.Output(In, Env) else In;
        }

        pub fn run(env: anytype, up: anytype, out: anytype) !void {
            const In = @TypeOf(up.*).Item;
            if (@sizeOf(In) == 0) @compileError("queue and concurrent need nonempty input items");
            const C = Channel(In, @TypeOf(env.*), @TypeOf(out));
            const io = env.get(Io);
            var buffer: [capacity]In = undefined;
            var input = [_]Demand{.{ .io = io }};
            var channel = C{ .queue = .init(&buffer), .demand = &input[0] };
            out.demand.queue = &channel.queue.type_erased;
            out.demand.upstream = &input;
            defer out.demand.stop();
            if (body != null) {
                channel.join = .init(out.demand);
                for (&channel.join.paths) |*worker| worker.last = &channel.join.last;
            }

            var workers: Io.Group = .init;
            errdefer {
                channel.closed.store(true, .release);
                channel.queue.close(io);
                workers.cancel(io);
            }
            for (0..count) |i| try workers.concurrent(io, C.drain, .{ &channel, env, out, i });
            try up.run(env, &channel);
            channel.queue.close(io);
            // A handler can consume cancellation. Mark the queue closed
            // before canceling workers so they cannot take another item.
            for (0..count) |_| try channel.finished.wait(io);
            try workers.await(io);
            if (body != null and Output(In, @TypeOf(env.*)) != void and !out.stopped()) out.push(.end);
        }

        fn Channel(In: type, Env: type, Out: type) type {
            // One end accepts pushes. The other is an ordinary source.
            const T = Output(In, Env);
            return struct {
                pub const Item = In;
                queue: Io.Queue(In),
                demand: *Demand,
                closed: atomic(bool) = .init(false),
                finished: Io.Semaphore = .{},
                join: if (body != null) Join(count) else void = undefined,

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
                    const dest = if (body != null) c.join.path(T, i, down) else down;
                    defer dest.demand.stop();
                    if (body) |child| return child.implementation.run(e, c, dest);
                    return c.run(e, dest);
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

        pub fn path(s: *Self, T: type, i: usize, out: anytype) Path(T, @TypeOf(out)) {
            return .{ .shared = s, .demand = &s.paths[i], .out = out };
        }
        fn Path(T: type, Down: type) type {
            return struct {
                shared: *Self,
                demand: *Demand,
                out: Down,

                pub fn stopped(l: @This()) bool {
                    return l.shared.stopped.load(.acquire);
                }
                pub fn push(l: @This(), step: Step(T)) void {
                    if (step == .end) return l.demand.stop();
                    const io = l.demand.io;
                    l.shared.lock.lock(io) catch return io.recancel();
                    defer l.shared.lock.unlock(io);
                    if (l.stopped()) return;
                    l.out.push(step);
                    if (l.out.stopped()) {
                        l.shared.stopped.store(true, .release);
                        l.out.demand.stop();
                    }
                }
            };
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
    };
    if (!Program.parallel) return Program.run(env, up, Root{ .demand = {} });

    const Env = @TypeOf(env.*);
    if (comptime !Env.has(Io)) @compileError("queue and concurrent need std.Io in run dependencies");
    const io = env.get(Io);
    var demand = Demand{ .io = io };
    const root = Root{ .demand = &demand };
    if (comptime !Env.has(*core.Cancellation)) {
        try Program.run(env, up, root);
        return io.checkCancel();
    }

    const Result = @TypeOf(Program.run(env, up, root));
    const Task = struct {
        fn start(e: *const Env, source: @TypeOf(up), out: Root) Result {
            return Program.run(e, source, out);
        }
    };
    const Outcome = union(enum) { ran: Result, canceled: Io.Cancelable!void };
    var results: [2]Outcome = undefined;
    var select = Io.Select(Outcome).init(io, &results);
    defer select.cancelDiscard();
    try select.concurrent(.canceled, core.Cancellation.wait, .{ env.get(*core.Cancellation), io });
    try select.concurrent(.ran, Task.start, .{ env, up, root });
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
