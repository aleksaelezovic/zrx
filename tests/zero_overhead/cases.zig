//! The build compiles each export twice. The optimized instruction shapes
//! are compared by tools/same_code.zig and the results by behavior.zig.
const z = @import("zrx");
const use_zrx = @import("variant").with_zrx;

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
const store = @import("stages.zig").store;
pub const loops = @import("loops.zig");
comptime {
    _ = loops;
}

const total = z.pipe(.{
    z.flatten(),
    z.map(scale),
    z.filter(isOdd),
    z.fold(0, add),
    store,
});

pub fn sumScaled(comptime pipeline: bool, items: []const u32, by: u32) u64 {
    var sum: u64 = 0;
    if (pipeline) {
        total.once(.{ Scale{ .by = by }, &sum }, items);
    } else {
        for (items) |n| {
            const v = n *% by;
            if (v % 2 == 1) sum +%= v;
        }
    }
    return sum;
}

export fn same_sum_scaled(ptr: [*]const u32, len: usize, by: u32) u64 {
    return sumScaled(use_zrx, ptr[0..len], by);
}

fn read(items: []const u32, _: void) []const u32 {
    return items;
}
fn triple() Scale {
    return .{ .by = 3 };
}

pub fn scoped(comptime pipeline: bool, items: []const u32) u64 {
    if (!pipeline) return sumScaled(false, items, 3);
    const child = z.app(.{ z.resource(triple, null), z.pipe(.{ z.map(read), total }) });
    const app = z.app(.{ z.input([]const u32), z.input(*u64), z.value(Scale{ .by = 0 }), child });
    var sum: u64 = 0;
    app.run(.{ items, &sum }) catch unreachable;
    return sum;
}

export fn same_scoped(ptr: [*]const u32, len: usize) u64 {
    return scoped(use_zrx, ptr[0..len]);
}

fn accumulate(sum: *u64, n: u32) error{Zero}!void {
    if (n == 0) return error.Zero;
    sum.* +%= n;
}

pub fn untilZero(comptime pipeline: bool, items: []const u32) u64 {
    var sum: u64 = 0;
    if (pipeline) {
        const p = z.pipe(.{ z.flatten(), z.map(accumulate), z.terminate() });
        p.once(.{&sum}, items);
    } else {
        for (items) |n| {
            if (n == 0) break;
            sum +%= n;
        }
    }
    return sum;
}

export fn same_until_zero(ptr: [*]const u32, len: usize) u64 {
    return untilZero(use_zrx, ptr[0..len]);
}

fn remember(last: *u32, n: u32) void {
    last.* = n;
}
const discard = z.stream(struct {
    const Self = @This();
    pub const Output = z.End;
    pub fn push(_: *Self, _: u32, _: void) z.Flow {
        return .more;
    }
});

pub fn lastOdd(comptime pipeline: bool, items: []const u32) u32 {
    var last: u32 = 0;
    if (pipeline) {
        const p = z.pipe(.{ z.flatten(), z.filter(isOdd), z.tap(remember), discard });
        p.once(.{&last}, items);
    } else {
        for (items) |n| {
            if (n % 2 == 1) last = n;
        }
    }
    return last;
}

export fn same_last_odd(ptr: [*]const u32, len: usize) u32 {
    return lastOdd(use_zrx, ptr[0..len]);
}

pub fn firstOdd(comptime pipeline: bool, items: []const u32) u32 {
    if (pipeline) return z.pipe(.{ z.flatten(), z.filter(isOdd) }).once(.{}, items) orelse 0;
    for (items) |item| if (isOdd(item)) return item;
    return 0;
}

export fn same_first_odd(ptr: [*]const u32, len: usize) u32 {
    return firstOdd(use_zrx, ptr[0..len]);
}

pub fn capturedSum(comptime pipeline: bool, items: []const u32) u64 {
    if (pipeline) return z.pipe(.{ z.flatten(), z.fold(0, add) }).once(.{}, items).?;
    var sum: u64 = 0;
    for (items) |item| sum +%= item;
    return sum;
}

export fn same_captured_sum(ptr: [*]const u32, len: usize) u64 {
    return capturedSum(use_zrx, ptr[0..len]);
}
