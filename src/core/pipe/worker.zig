const std = @import("std");
const Io = std.Io;
const Atomic = std.atomic.Value;
const assert = @import("../assert.zig");
const utils = @import("../utils.zig");
const pipes = @import("../pipe.zig");
const runtime = @import("../workers.zig");
const forks = @import("fork_join.zig");
const Sequence = @import("sequence.zig").Sequence;
const Continuation = @import("sequence.zig").Continuation;
const Join = @import("join.zig").Join;
const Receiver = @import("join.zig").Receiver;
const Pipe = pipes.Pipe;
const Flow = pipes.Flow;
const End = pipes.End;

/// One queued path. Capacity counts waiting items. The worker continues
/// downstream after its body. An empty tuple is a bare handoff. Queued
/// pointers and slices still borrow their original storage.
pub fn worker(comptime capacity: usize, comptime ops: anytype) Pipe {
    comptime assert.capacity(capacity);

    const body: Pipe = if (@TypeOf(ops) == @TypeOf(.{})) .{ .pipe = &.{} } else utils.asPipe(ops);
    return forks.forkJoin(&.{body}, Queue(capacity));
}

/// Each worker has private synchronous state. N workers share N waiting slots.
/// Their pushes into the continuation are serialized and can arrive out of order.
pub fn concurrent(comptime count: usize, comptime ops: anytype) Pipe {
    const body = utils.asPipe(ops);
    comptime {
        assert.workerCount(count);
        assert.synchronous(body);
    }

    const children: [count]Pipe = @splat(body);
    return forks.forkJoin(&children, Queue(count));
}

fn Queue(comptime capacity: usize) type {
    return struct {
        pub const starts_workers = true;

        pub fn Instance(In: type) type {
            return Inbox(In, capacity);
        }
    };
}

// One queue feeds every child. A reader claims work only after the previous
// push returns. Closing stops new sends while accepted items can still drain.
fn Inbox(In: type, comptime capacity: usize) type {
    assert.buffered(In);

    return struct {
        const Self = @This();
        pub const Item = In;

        buffer: [capacity]In = undefined,
        inbox: Io.Queue(In) = undefined,

        pub fn start(self: *Self, input: *runtime.Demand) runtime.Demand {
            // The queue borrows the buffer only once the root is in place.
            self.inbox = .init(&self.buffer);
            input.scope.register(&self.inbox.type_erased);
            return .{
                .scope = input.scope,
                .upstream = input,
                .target = .{ .inbox = &self.inbox.type_erased },
            };
        }

        pub fn push(self: *Self, item: In, demand: *runtime.Demand) Flow {
            return demand.upstream.?.send(&self.inbox, item);
        }

        pub fn run(self: *Self, demand: *runtime.Demand, out: anytype) Io.Cancelable!void {
            const scope = demand.scope;
            const io = scope.io;
            while (!demand.done()) {
                const item = self.inbox.getOne(io) catch |err| switch (err) {
                    error.Closed => return,
                    error.Canceled => return error.Canceled,
                };
                if (scope.canceled.load(.acquire) or demand.done()) return;
                if (out.push(item) == .done) return;
            }
        }

        pub fn close(self: *Self, io: Io) void {
            self.inbox.close(io);
        }
    };
}

pub fn Consumers(In: type, Source: type, comptime children: []const Pipe) type {
    // Both constructors give every reader the same body definition.
    const child = children[0];
    const ops = if (child == .pipe) child.pipe else children[0..1];
    return Pool(In, Source, children.len, ops, void);
}

fn Pool(In: type, Source: type, comptime n: usize, comptime ops: []const Pipe, Tail: type) type {
    const Body = if (ops.len == 1) ops[0].Instance(In) else Sequence(In, ops);
    const nested = runtime.tasks(Body) != 0;
    const forwards = !nested and Body.Output != null;

    return struct {
        const Self = @This();
        pub const Output = if (Tail == void) Body.Output else Tail.Output;
        pub const tasks = n + runtime.tasks(Body) + runtime.tasks(Tail);

        pub fn Then(comptime rest: []const Pipe) type {
            // One reader owns the rest. Several readers share one continuation.
            if (n == 1) return Pool(In, Source, 1, ops ++ rest, void);
            return Pool(In, Source, n, ops, Continuation(Body.Output, Tail, rest));
        }

        bodies: [n]Body,
        source: Source = .{},
        // Stop the producer when the last reader leaves. The last writer
        // can leave later, after its body has flushed.
        readers: Atomic(usize) = .init(n),
        output: Join(if (Body.Output == null) 1 else n, Tail),

        pub fn init(di: anytype) Self {
            return .{
                .bodies = @splat(Body.init(di)),
                .output = .init(di),
            };
        }

        pub fn start(self: *Self, input: *runtime.Demand, down: anytype) Io.ConcurrentError!void {
            const scope = input.scope;
            self.output.demand = self.source.start(input);
            if (nested) try self.bodies[0].start(&self.output.demand, down);
            if (forwards) try self.output.start(down);

            const Reader = struct {
                fn run(owner: *Self, body: *Body, dest: @TypeOf(down)) Io.Cancelable!void {
                    try owner.work(body, dest);
                }
            };
            for (&self.bodies) |*body| {
                try scope.group.concurrent(scope.io, Reader.run, .{ self, body, down });
            }
        }

        pub fn push(self: *Self, item: In, _: anytype) Flow {
            return self.source.push(item, &self.output.demand);
        }

        pub fn retired(self: *const Self) bool {
            return self.output.closed() or self.readers.load(.acquire) == 0;
        }

        pub fn close(self: *Self, _: Flow, _: anytype) void {
            self.source.close(self.output.demand.scope.io);
        }

        fn work(self: *Self, body: *Body, down: anytype) Io.Cancelable!void {
            const scope = self.output.demand.scope;
            defer scope.finished.post(scope.io);

            const dest = if (Body.Output == null)
                End{}
            else if (n == 1)
                down
            else
                Receiver(Self, @TypeOf(down), null){ .owner = self, .down = down };
            var root = pipes.Root(In, *Body, @TypeOf(dest)){ .instance = body, .receiver = dest };
            try self.source.run(&self.output.demand, &root);

            // The last reader must wake the producer before any final push can block.
            if (self.readers.fetchSub(1, .acq_rel) == 1) {
                self.source.close(scope.io);
                self.output.demand.upstream.?.stop();
            }

            if (scope.canceled.load(.acquire)) return;
            if (!nested and self.output.closed())
                body.close(.done, End{})
            else
                root.close();
            if (forwards) self.output.leave(down);
        }
    };
}
