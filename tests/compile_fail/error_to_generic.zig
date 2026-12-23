const z = @import("zrx");
fn parse(_: u8) error{Bad}!u8 {
    return error.Bad;
}
fn ignore(_: anytype) void {}
test {
    try z.pipe(.{ z.map(parse), z.forEach(ignore) }).run(z.fromSlice(&[_]u8{}), .{@import("std").testing.io});
}
