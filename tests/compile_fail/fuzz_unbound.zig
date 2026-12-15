const z = @import("zrx");

test {
    z.program(z.testing.fuzz(u8), .{z.drain()}).run(.{});
}
