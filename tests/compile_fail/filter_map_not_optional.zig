const z = @import("zrx");

fn identity(x: u8) u8 {
    return x;
}

test {
    try z.run(z.pipe(.{ z.filterMap(identity), z.drain() }), z.fromSlice("abc"));
}
