//! One run owns every worker. Start them before the source, then join them
//! before releasing any resources. A failed start tears down the whole group.
const std = @import("std");
const Io = std.Io;
const Atomic = std.atomic.Value;
const pipes = @import("pipe.zig");
const sources = @import("source.zig");
const Flow = pipes.Flow;

pub fn tasks(Instance: type) usize {
    return if (Instance != void and @hasDecl(Instance, "tasks")) Instance.tasks else 0;
}

pub fn run(root: anytype, source: anytype, di: anytype, comptime count: usize) !void {
    const io = di.get(Io);
    var queues: [count]*Io.TypeErasedQueue = undefined;
    var scope: Scope = .{ .io = io, .queues = &queues };
    errdefer scope.abort();

    var event: Io.Event = .unset;
    var input = Demand{ .scope = &scope, .target = .{ .source = &event } };
    const Driver = struct {
        root: @TypeOf(root),
        input: *Demand,

        pub fn push(self: @This(), item: @TypeOf(source).Item) Flow {
            const clock = self.input.scope.io;
            if (self.input.done()) return .done;
            clock.checkCancel() catch {
                clock.recancel();
                return .done;
            };
            return self.root.push(item);
        }

        pub fn wait(self: @This(), timeout: Io.Timeout) Io.Event.WaitTimeoutError!void {
            const clock = self.input.scope.io;
            // A source returns void. Preserve cancellation for the caller of run.
            self.input.target.source.waitTimeout(clock, timeout) catch |err| {
                if (err == error.Canceled) clock.recancel();
                return err;
            };
        }
    };
    try io.checkCancel();
    try root.start(&input);
    try io.checkCancel();
    var out = Driver{ .root = root, .input = &input };
    sources.run(source, di, &out);
    try io.checkCancel();
    root.close();

    // Awaiting the group directly can propagate cancellation to a handler
    // before we can mark the run canceled and wake all blocked queues.
    for (0..count) |_| try scope.finished.wait(io);
    try scope.group.await(io);
    try io.checkCancel();
}

// Demand travels upstream. Ending one path only wakes the producer if
// that was the last live path. Closing an inbox normally still drains it.
pub const Demand = struct {
    scope: *Scope,
    upstream: ?*Demand = null,
    // Only the owner of a path enters its final flush.
    flushing: bool = false,
    independent: bool = false,
    waiting: Atomic(?*Io.TypeErasedQueue) = .init(null),
    ended: Atomic(bool) = .init(false),
    target: union(enum) {
        source: *Io.Event,
        inbox: *Io.TypeErasedQueue,
        path: *Atomic(usize),
        join: []const *Demand,
    },

    pub fn done(self: *const Demand) bool {
        return self.ended.load(.acquire);
    }

    // A shared stop can arrive while we are blocked on a different path.
    // Publish that inbox before checking for a stop. The paired operations
    // in stop() ensure one side observes the other. Accepted items still drain.
    pub fn send(self: *Demand, inbox: anytype, item: anytype) Flow {
        if (self.independent and !self.flushing) {
            const parent = self.upstream.?;
            parent.waiting.store(&inbox.type_erased, .seq_cst);
            defer parent.waiting.store(null, .seq_cst);
            if (parent.ended.load(.seq_cst)) return .done;
            return parent.send(inbox, item);
        }
        inbox.putOne(self.scope.io, item) catch |err| {
            if (err == error.Canceled) self.scope.io.recancel();
            return .done;
        };
        return .more;
    }

    pub fn stop(self: *Demand) void {
        if (self.ended.swap(true, .seq_cst)) return;
        if (self.waiting.load(.seq_cst)) |queue| queue.close(self.scope.io);
        switch (self.target) {
            .source => |event| event.set(self.scope.io),
            .inbox => |queue| queue.close(self.scope.io),
            .path => |remaining| if (remaining.fetchSub(1, .acq_rel) != 1) return,
            .join => |writers| for (writers) |writer| writer.stop(),
        }
        if (self.upstream) |up| up.stop();
    }
};

pub const Scope = struct {
    io: Io,
    group: Io.Group = .init,
    finished: Io.Semaphore = .{},
    canceled: Atomic(bool) = .init(false),
    queues: []*Io.TypeErasedQueue,
    registered: usize = 0,

    pub fn register(self: *Scope, queue: *Io.TypeErasedQueue) void {
        self.queues[self.registered] = queue;
        self.registered += 1;
    }

    fn abort(self: *Scope) void {
        self.canceled.store(true, .release);
        for (self.queues[0..self.registered]) |q| q.close(self.io);
        self.group.cancel(self.io);
    }
};
