//! Demand travels upstream independently of success or failure of the run.
const std = @import("std");
const Io = std.Io;
const di = @import("di.zig");

pub const Stop = struct {
    event: *Io.Event,

    pub fn requested(self: Stop) bool {
        return self.event.isSet();
    }

    pub fn wait(self: Stop, io: Io) Io.Cancelable!void {
        return self.event.wait(io);
    }
};

/// Each fan-out path withdraws once. A chain of queues shares one demand.
pub const Demand = struct {
    parent: ?*Demand = null,
    siblings: *std.atomic.Value(usize) = undefined,
    completed: std.atomic.Value(bool) = .init(false),
    event: Io.Event = .unset,

    pub fn withdraw(self: *Demand, io: Io) void {
        var node = self;
        while (true) {
            if (node.completed.swap(true, .acq_rel)) return;
            const parent = node.parent orelse return node.event.set(io);
            if (node.siblings.fetchSub(1, .acq_rel) != 1) return;
            node = parent;
        }
    }
};

/// Splits in series can share upstream demand, but each counts its own paths.
pub fn Fork(comptime n: usize) type {
    return struct {
        remaining: std.atomic.Value(usize),
        paths: [n]Demand,

        pub fn init(self: *@This(), parent: *Demand) void {
            self.remaining = .init(n);
            for (&self.paths) |*path| path.* = .{ .parent = parent, .siblings = &self.remaining };
        }
    };
}

pub const Scope = struct {
    const Outcome = union(enum) { running, done, failed: usize, unlaunched, cancelled };
    mutex: Io.Mutex = .init,
    outcome: Outcome = .running,
    changed: Io.Event = .unset,
    remaining: usize = 0,
    io: Io,

    pub fn active(self: *Scope) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.outcome == .running;
    }

    // A merge can stop idle sibling sources when its output is done.
    pub fn stop(self: *Scope) void {
        self.settle(.done);
    }

    fn settle(self: *Scope, outcome: Outcome) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (outcome == .cancelled or self.outcome == .running) self.outcome = outcome;
        self.changed.set(self.io);
    }

    fn Result(Task: type) type {
        return @typeInfo(@TypeOf(Task.run)).@"fn".return_type.?;
    }

    fn Runner(Task: type) type {
        return struct {
            fn start(scope: *Scope, task: Task, index: usize, result: *Result(Task)) void {
                result.* = task.run(scope);
                scope.mutex.lockUncancelable(scope.io);
                defer scope.mutex.unlock(scope.io);
                if (result.*) |_| {} else |_| {
                    if (scope.outcome == .running) scope.outcome = .{ .failed = index };
                }
                scope.remaining -= 1;
                if (scope.remaining == 0 or scope.outcome != .running) scope.changed.set(scope.io);
            }
        };
    }

    pub fn run(self: *Scope, tasks: anytype) !void {
        const types = comptime di.types(@TypeOf(tasks));
        const Results = comptime blk: {
            var list: [types.len]type = undefined;
            for (types, &list) |T, *R| R.* = Result(T);
            break :blk @Tuple(&list);
        };
        var results: Results = undefined;
        var group: Io.Group = .init;
        self.remaining = types.len;
        // Keep the caller's cancellation pending through task creation.
        const previous = self.io.swapCancelProtection(.blocked);
        inline for (types, 0..) |T, i| {
            if (self.active()) group.concurrent(self.io, Runner(T).start, .{ self, tasks[i], i, &results[i] }) catch {
                self.settle(.unlaunched);
            };
        }
        _ = self.io.swapCancelProtection(previous);
        self.changed.wait(self.io) catch self.settle(.cancelled);
        if (!self.active()) {
            inline for (tasks) |task| if (@hasDecl(@TypeOf(task), "abort")) task.abort();
        }
        group.cancel(self.io);
        try self.io.checkCancel();
        switch (self.outcome) {
            .running, .done => {},
            .cancelled => return error.Canceled,
            .unlaunched => return error.ConcurrencyUnavailable,
            .failed => |index| inline for (types, 0..) |_, i| {
                if (index == i) return results[i];
            },
        }
    }
};
