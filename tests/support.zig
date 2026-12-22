//! Shared test helpers.
const std = @import("std");
const z = @import("zrx");

/// What a sink was given, in order. A sink after a join is pushed to by
/// one producer at a time, so this needs no lock.
pub const Log = struct {
    items: [256]u32 = undefined,
    len: usize = 0,

    pub fn slice(log: *const Log) []const u32 {
        return log.items[0..log.len];
    }

    pub fn expect(log: *const Log, expected: []const u32) !void {
        try std.testing.expectEqualSlices(u32, expected, log.slice());
    }
};

pub fn store(log: *Log, item: u32) void {
    log.items[log.len] = item;
    log.len += 1;
}

/// Counts calls from any number of tasks.
pub const Count = struct {
    n: std.atomic.Value(u32) = .init(0),

    pub fn get(self: *const Count) u32 {
        return self.n.load(.acquire);
    }
};

pub fn count(counter: *Count, _: u32) void {
    _ = counter.n.fetchAdd(1, .acq_rel);
}

pub fn add(sum: u32, item: u32) u32 {
    return sum + item;
}
pub fn even(item: u32) bool {
    return item % 2 == 0;
}
pub fn double(item: u32) u32 {
    return item * 2;
}
pub fn pass(item: u32) u32 {
    return item;
}

/// These tests deliberately turn an error item into a failed push.
pub const raise: z.Pipe = .init(.{ .output = u32, .push = struct {
    fn push(_: *void, input: anytype, _: anytype, out: anytype) !z.Flow {
        return out.push(z.Step(u32){ .item = if (input.item) |v| try v else null, .flow = input.flow });
    }
}.push });
