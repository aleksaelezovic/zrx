//! Run with zig build benchmark. Compare the measured times on this host.
//! The optimized-code comparison lives in zig build zero-overhead.
const std = @import("std");
const zrx = @import("zrx");
const pipe = zrx.pipe;
const map = zrx.map;
const filter = zrx.filter;
const fold = zrx.fold;

const Scale = struct { by: u32 };

fn scale(factor: Scale, value: u32) u32 {
    return value *% factor.by;
}
fn isOdd(value: u32) bool {
    return value % 2 == 1;
}
fn add(sum: u64, value: u32) u64 {
    return sum +% value;
}
const store = zrx.stream(struct {
    const Self = @This();
    pub const Output = zrx.End;
    out: *u64,

    pub fn push(self: *Self, value: u64, _: void) zrx.Flow {
        self.out.* = value;
        return .done;
    }
});

const direct = pipe(.{
    zrx.flatten(),
    map(scale),
    filter(isOdd),
    fold(0, add),
    store,
});

fn byHand(items: []const u32, by: u32) u64 {
    var sum: u64 = 0;
    for (items) |value| {
        const scaled = value *% by;
        if (scaled % 2 == 1) sum +%= scaled;
    }
    return sum;
}

fn byPipe(items: []const u32, by: u32) u64 {
    var total: u64 = 0;
    direct.once(.{ Scale{ .by = by }, &total }, items);
    return total;
}

const trials = 7;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const count: usize = (1 << 22) + 1;
    const items = try init.gpa.alloc(u32, count);
    defer init.gpa.free(items);
    io.random(std.mem.sliceAsBytes(items));
    var by: u32 = 3;
    std.mem.doNotOptimizeAway(&by);

    const expected = byHand(items, by);
    const labels = .{ "hand-written loop", "zrx pipeline" };
    var best: [labels.len]u64 = @splat(std.math.maxInt(u64));
    for (0..trials) |_| {
        inline for (0..labels.len) |variant| {
            const start = std.Io.Timestamp.now(io, .awake);
            const result = if (variant == 0) byHand(items, by) else byPipe(items, by);
            const elapsed: u64 = @intCast(start.untilNow(io, .awake).toNanoseconds());
            if (result != expected) return error.WrongResult;
            best[variant] = @min(best[variant], elapsed);
        }
    }

    var buffer: [512]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(io, &buffer);
    const w = &out.interface;
    try w.print("{d} items, best of {d} runs\n", .{ count, trials });
    inline for (labels, 0..) |label, variant| {
        const per_item = @as(f64, @floatFromInt(best[variant])) / @as(f64, @floatFromInt(count));
        try w.print("  {s:<46} {d:>8.3} ns/item\n", .{ label, per_item });
    }
    try w.flush();
}
