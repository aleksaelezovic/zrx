const z = @import("zrx");

fn checked(x: u8) [2]error{Invalid}!u8 {
    return .{ x, error.Invalid };
}

test {
    try z.run(z.pipe(.{ z.flatMap(checked), z.drain() }), z.fromSlice("a"));
}
