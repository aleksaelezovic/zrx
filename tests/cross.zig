//! Hosted targets also compile resource acquisition and concurrent execution.
const std = @import("std");
const z = @import("zrx");

const Counter = struct {
    count: usize,
    fn open() Counter {
        return .{ .count = 0 };
    }
    fn close(self: *Counter) void {
        std.debug.assert(self.count <= 1);
    }
};

const count = z.stream(struct {
    const Self = @This();
    pub const Output = z.End;
    counter: *Counter,
    pub fn push(self: *Self, _: void, _: void) z.Flow {
        self.counter.count += 1;
        return .done;
    }
});

export fn zrx_cross_tasks(io: *const std.Io) bool {
    const job = z.app(.{ z.resource(Counter.open, Counter.close), count });
    const pair = z.app(.{ z.input(std.Io), job, job });
    pair.run(.{io.*}) catch return false;
    return true;
}
