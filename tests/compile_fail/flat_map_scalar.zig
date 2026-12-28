const z = @import("zrx");

fn identity(x: u8) u8 {
    return x;
}

test {
    try z.run(z.pipe(.{ z.flatMap(identity), z.drain() }), z.fromSlice("a"));
}
