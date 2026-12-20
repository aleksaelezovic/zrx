//! Where several producers meet one input: the paths of a split, the
//! workers of `concurrent`, the sources of `merge`. Each producer is given
//! a port to it. Producers on one task push straight through. Producers on
//! tasks of their own take turns. Either way the input is finished once,
//! by the last producer to finish.
//!
//! An owner keeps the input in a field `join`. Where the producers are on
//! tasks of their own it also has `io`, and `stopInput()`, which is called
//! once the input is done.
const std = @import("std");
const core = @import("pipe.zig");

pub fn Input(comptime n: usize, comptime threaded: bool) type {
    const shared = threaded and n > 1;
    const counted = n > 1;
    return struct {
        const Self = @This();
        closed: if (threaded) std.atomic.Value(bool) else bool = if (threaded) .init(false) else false,
        mutex: if (shared) std.Io.Mutex else void = if (shared) .init else {},
        /// The producers that have not finished.
        open: if (shared) std.atomic.Value(usize) else if (counted) usize else void =
            if (shared) .init(n) else if (counted) n else {},

        pub fn stopped(self: *Self) bool {
            return if (threaded) self.closed.load(.acquire) else self.closed;
        }

        pub fn close(self: *Self) void {
            if (threaded) self.closed.store(true, .release) else self.closed = true;
        }

        /// One producer has nothing to share, and a sink takes nothing.
        pub fn Port(Owner: type, Down: type) type {
            if (!counted or Down == core.Closed) return Down;
            return struct {
                owner: *Owner,
                down: Down,

                pub fn push(port: @This(), item: anytype) !core.Flow {
                    const owner = port.owner;
                    const input = &owner.join;
                    if (shared) try input.mutex.lock(owner.io);
                    defer if (shared) input.mutex.unlock(owner.io);
                    if (input.stopped()) return .done;
                    errdefer input.close();
                    const flow = try port.down.push(item);
                    if (flow == .done) {
                        input.close();
                        if (shared) owner.stopInput();
                    }
                    return flow;
                }

                pub fn finish(port: @This()) !void {
                    const input = &port.owner.join;
                    if (shared) {
                        if (input.open.fetchSub(1, .acq_rel) != 1) return;
                    } else {
                        input.open -= 1;
                        if (input.open != 0) return;
                    }
                    return port.down.finish();
                }
            };
        }

        pub fn connect(owner: anytype, down: anytype) Port(@TypeOf(owner.*), @TypeOf(down)) {
            if (!counted or @TypeOf(down) == core.Closed) return down;
            return .{ .owner = owner, .down = down };
        }
    };
}
