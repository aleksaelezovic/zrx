const zrx = @import("zrx");

test {
    zrx.program(zrx.range(u32, 0, 1), .{
        zrx.using(zrx.constant(.{@as(u32, 2)}), .{zrx.drain()}),
    }).run(.{@as(u32, 1)});
}
