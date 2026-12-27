const z = @import("zrx");

test {
    try z.run(z.pipe(.{ z.drain(), z.take(1) }), z.fromSlice("abc"));
}
