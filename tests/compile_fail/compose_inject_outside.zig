const z = @import("zrx");

test {
    z.program(z.fromValue(@as(u32, 1)), .{ z.map(z.inject), z.drain() }).run(.{});
}
