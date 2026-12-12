const zrx = @import("zrx");

test {
    zrx.program(zrx.range(u32, 0, 1), .{
        zrx.using(zrx.constant(.{}), .{ zrx.queue(2), zrx.drain() }),
    }).run(.{@import("std").testing.io});
}
