const z = @import("zrx");

fn parse(_: u8) error{Bad}!u8 {
    return error.Bad;
}
fn consume(_: error{Bad}!u8) void {}

test {
    try z.run(z.pipe(.{ z.filterMap(parse), z.forEach(consume) }), z.fromSlice("abc"));
}
