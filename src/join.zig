//! Each producer gets a port to the same input. Inline producers finish
//! in structural order. Independent producers finish on their own tasks.
const std = @import("std");
const core = @import("pipe.zig");

pub fn Input(comptime n: usize, comptime threaded: bool) type {
    const shared = threaded and n > 1;
    return struct {
        const Self = @This();
        closed: if (threaded) std.atomic.Value(bool) else bool = if (threaded) .init(false) else false,
        mutex: if (shared) std.Io.Mutex else void = if (shared) .init else {},
        remaining: if (shared) std.atomic.Value(usize) else void = if (shared) .init(n) else {},

        pub fn stopped(self: *Self) bool {
            return if (threaded) self.closed.load(.acquire) else self.closed;
        }

        pub fn close(self: *Self) void {
            if (threaded) self.closed.store(true, .release) else self.closed = true;
        }

        pub fn Port(Owner: type, Down: type) type {
            if (n == 1 or Down == core.Closed) return Down;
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
                    if (shared and port.owner.join.remaining.fetchSub(1, .acq_rel) == 1)
                        try core.end(port.down);
                }
            };
        }

        pub fn finishPaths(owner: anytype, paths: anytype, down: anytype) !void {
            const out = connect(owner, down);
            inline for (paths) |*path| try core.finishState(path, out);
            if (!threaded and n > 1) try core.end(down);
        }

        pub fn connect(owner: anytype, down: anytype) Port(@TypeOf(owner.*), @TypeOf(down)) {
            if (n == 1 or @TypeOf(down) == core.Closed) return down;
            return .{ .owner = owner, .down = down };
        }
    };
}
