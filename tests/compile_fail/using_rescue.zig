const zrx = @import("zrx");

fn report(_: anyerror) void {}

test {
    zrx.program(zrx.range(u32, 0, 1), .{
        zrx.using(zrx.constant(.{zrx.rescue(report)}), .{zrx.drain()}),
    }).run(.{});
}
