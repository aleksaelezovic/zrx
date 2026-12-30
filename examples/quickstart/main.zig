const std = @import("std");
const zrx = @import("zrx");
const pipe = zrx.pipe;
const flatten = zrx.flatten;
const map = zrx.map;
const fold = zrx.fold;
const stream = zrx.stream;

const squares = pipe(.{
    flatten(),
    map(square),
    fold(0, add),
    printTotal,
});

pub fn main() void {
    squares.runOne(.{}, [_]u32{ 1, 2, 3 });
}

fn square(n: u32) u32 {
    return n * n;
}

fn add(total: u32, n: u32) u32 {
    return total + n;
}

const printTotal = stream(struct {
    pub const Output = zrx.End;

    pub fn push(_: *@This(), total: u32, _: void) zrx.Flow {
        std.debug.print("total: {d}\n", .{total});
        return .done;
    }
});
