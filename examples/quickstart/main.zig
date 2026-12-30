const std = @import("std");
const zrx = @import("zrx");
const pipe = zrx.pipe;
const flatten = zrx.flatten;
const map = zrx.map;
const fold = zrx.fold;

const squares = pipe(.{
    flatten(),
    map(square),
    fold(0, add),
});

pub fn main() void {
    const total = squares.once(.{}, [_]u32{ 1, 2, 3 }).?;
    std.debug.print("total: {d}\n", .{total});
}

fn square(n: u32) u32 {
    return n * n;
}

fn add(total: u32, n: u32) u32 {
    return total + n;
}
