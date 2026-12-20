//! What a run with tasks needs beside its pipes: one scope that starts
//! them and waits, and a demand that tells the source when nobody wants
//! more. Demand travels upstream whether the run succeeds or fails.
const std = @import("std");
const Io = std.Io;
const di = @import("di.zig");

/// The run's signal to a source that nothing more is wanted. A source
/// that waits for something else than a push asks for it, by type, and
/// returns when it is set. A push answers `.done` either way.
pub const Stop = struct {
    demand: *Demand,

    pub fn requested(self: Stop) bool {
        return self.demand.event.isSet();
    }

    pub fn wait(self: Stop, io: Io) Io.Cancelable!void {
        return self.demand.event.wait(io);
    }
};

/// Whether input is still wanted. The root belongs to the run. A split
/// gives each path a child, and is done when all of them are. Pipes in
/// series share one.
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

/// Starts every task of a run and waits for them in one place. A task is a
/// value with `run(self, *Scope) !void`, and `abort(self)` if something
/// could wait on it after the run has failed. The first failure is the
/// run's: the others are aborted, asked to cancel and joined.
pub const Scope = struct {
    const Outcome = enum { running, failed, unlaunched, cancelled };
    mutex: Io.Mutex = .init,
    outcome: Outcome = .running,
    changed: Io.Event = .unset,
    remaining: usize = 0,
    io: Io,
    /// The demand of the run these tasks belong to. It is withdrawn where a
    /// failure is put on record, by the task that failed: a source that
    /// never waits is answered `.done` by its next push, and does not go on
    /// until the task that waits here has woken.
    demand: *Demand,

    /// Whether the run is still without a failure. A task asks before it
    /// finishes its pipe: the end of a stream that failed is not passed on.
    pub fn active(self: *Scope) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.outcome == .running;
    }

    fn settle(self: *Scope, outcome: Outcome) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (outcome == .cancelled or self.outcome == .running) self.outcome = outcome;
        self.demand.withdraw(self.io);
        self.changed.set(self.io);
    }

    fn Runner(Task: type, Errors: type) type {
        return struct {
            fn start(scope: *Scope, task: Task, failure: *Errors) void {
                const result = task.run(scope);
                scope.mutex.lockUncancelable(scope.io);
                defer scope.mutex.unlock(scope.io);
                if (result) |_| {} else |err| {
                    if (scope.outcome == .running) {
                        scope.outcome = .failed;
                        failure.* = err;
                        scope.demand.withdraw(scope.io);
                    }
                }
                scope.remaining -= 1;
                if (scope.remaining == 0 or scope.outcome != .running) scope.changed.set(scope.io);
            }
        };
    }

    pub fn run(self: *Scope, tasks: anytype) !void {
        const Errors = comptime blk: {
            var E: type = error{};
            for (di.types(@TypeOf(tasks))) |Task| {
                const R = @typeInfo(@TypeOf(Task.run)).@"fn".return_type.?;
                E = E || @typeInfo(R).error_union.error_set;
            }
            break :blk E;
        };
        var failure: Errors = undefined;
        var group: Io.Group = .init;
        self.remaining = tasks.len;
        // Keep the caller's cancellation pending through task creation.
        const previous = self.io.swapCancelProtection(.blocked);
        inline for (tasks) |task| {
            if (self.active()) group.concurrent(self.io, Runner(@TypeOf(task), Errors).start, .{ self, task, &failure }) catch {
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
            .running => {},
            .cancelled => return error.Canceled,
            .unlaunched => return error.ConcurrencyUnavailable,
            .failed => return failure,
        }
    }
};
