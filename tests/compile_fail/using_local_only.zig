const zrx = @import("zrx");

fn consume(_: u16, _: u32) void {}

test {
    zrx.program(zrx.range(u32, 0, 1), .{
        zrx.using(zrx.constant(.{@as(u16, 1)}), .{zrx.tap(consume)}),
        zrx.forEach(consume),
    }).run(.{});
}
