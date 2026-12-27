const z = @import("zrx");

fn parse(_: u8) error{Bad}!?u8 {
    return error.Bad;
}

test {
    try z.run(z.pipe(.{ z.filterMap(parse), z.drain() }), z.fromSlice("abc"));
}
