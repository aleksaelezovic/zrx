const z = @import("zrx");
fn parse(_: u8) error{Bad}!u8 {
    return error.Bad;
}
fn constant(_: anytype) u8 {
    return 0;
}
test {
    try z.pipe(.{ z.map(parse), z.map(constant), z.drain() }).run(z.fromSlice(&[_]u8{}), .{@import("std").testing.io});
}
