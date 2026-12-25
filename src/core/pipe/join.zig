const std = @import("std");
const Io = std.Io;
const Atomic = std.atomic.Value;
const runtime = @import("../workers.zig");
const pipes = @import("../pipe.zig");
const Flow = pipes.Flow;

// A synchronous join is driven entirely by its owner. Async writers share a
// receiver and the last one closes it after all their private flushes.
pub fn Join(comptime writers: usize, Tail: type) type {
    if (writers == 0) return Direct;
    // Another asynchronous stage takes responsibility for closing its own output.
    const forward = Tail == void or (Tail.Output != null and runtime.tasks(Tail) == 0);
    return struct {
        const Self = @This();
        const shared = writers > 1;
        const Mutex = if (shared) Io.Mutex else void;
        // The sender polls demand while writers update the mutex and tail.
        // Keep those writes off the sender's cache line for a shared join.
        demand: runtime.Demand align(if (shared) std.atomic.cache_line else @alignOf(runtime.Demand)) = undefined,
        tail: Tail,
        mutex: Mutex align(if (shared) std.atomic.cache_line else 1) = if (shared) .init else {},
        pending: if (shared) Atomic(usize) else void = if (shared) .init(writers) else {},

        pub fn init(di: anytype) Self {
            return .{ .tail = if (Tail == void) {} else .init(di) };
        }

        pub fn start(self: *Self, down: anytype) Io.ConcurrentError!void {
            if (comptime runtime.tasks(Tail) != 0) try self.tail.start(&self.demand, down);
            if (forward) down.attach(&self.demand);
        }

        pub fn closed(self: *const Self) bool {
            return self.demand.done();
        }

        pub fn push(self: *Self, item: anytype, down: anytype) Flow {
            const scope = self.demand.scope;
            if (shared) self.mutex.lockUncancelable(scope.io);
            defer if (shared) self.mutex.unlock(scope.io);
            if (self.closed() or scope.canceled.load(.acquire)) return .done;
            const flow = if (Tail == void) down.push(item) else self.tail.push(item, down);
            if (flow == .done) self.demand.stop();
            return flow;
        }

        pub fn leave(self: *Self, down: anytype) void {
            if (shared and self.pending.fetchSub(1, .acq_rel) != 1) return;
            if (self.demand.scope.canceled.load(.acquire)) return;
            if (Tail != void) {
                if (forward and down.closed())
                    self.tail.close(.done, pipes.End{})
                else
                    self.tail.close(.more, down);
            }
            if (forward) down.close();
        }
    };
}

const Direct = struct {
    // Once every path stops accepting input, pending final values can still join.
    state: enum { open, draining, closed } = .open,

    pub fn init(_: anytype) Direct {
        return .{};
    }

    pub fn closed(self: *const Direct) bool {
        return self.state == .closed;
    }

    pub fn push(self: *Direct, item: anytype, down: anytype) Flow {
        if (self.closed()) return .done;
        const flow = down.push(item);
        if (flow == .done) self.state = .closed;
        return flow;
    }
};

const Tag = struct { Union: type, name: [:0]const u8 };

// A child borrows one port into the join. Its writer is returned when the
// last producer on that path has finished, which can be after input stops.
pub fn Receiver(Owner: type, Down: type, comptime tag: ?Tag) type {
    return struct {
        owner: *Owner,
        down: Down,

        pub fn push(self: @This(), item: anytype) Flow {
            const value = if (tag) |t| @unionInit(t.Union, t.name, item) else item;
            return self.owner.output.push(value, self.down);
        }

        pub fn attach(self: @This(), producer: *runtime.Demand) void {
            const list = &self.owner.output.demand.target.join;
            self.owner.producers[list.len] = producer;
            list.* = self.owner.producers[0 .. list.len + 1];
        }

        pub fn closed(self: @This()) bool {
            return self.owner.output.closed();
        }

        pub fn close(self: @This()) void {
            self.owner.output.leave(self.down);
        }
    };
}
