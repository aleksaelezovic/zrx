const z = @import("zrx");
fn parse(_: u8) error{Bad}!u8 {
    return error.Bad;
}
fn consume(_: error{Bad}!u8) void {}
test {
    try z.pipe(.{ z.map(parse), z.skip(1), z.forEach(consume) }).run(z.fromSlice(&[_]u8{}), .{@import("std").testing.io});
}
