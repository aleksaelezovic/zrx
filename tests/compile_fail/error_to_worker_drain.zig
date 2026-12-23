const z = @import("zrx");
fn parse(_: u8) error{Bad}!u8 {
    return error.Bad;
}
test {
    try z.pipe(.{ z.map(parse), z.concurrent(2, z.drain()) }).run(z.fromSlice(&[_]u8{}), .{@import("std").testing.io});
}
