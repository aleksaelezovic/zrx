const z = @import("zrx");

test {
    try z.run(z.pipe(.{ z.batch(u8, 2), z.drain() }), z.fromValue(@as(u32, 1000)));
}
