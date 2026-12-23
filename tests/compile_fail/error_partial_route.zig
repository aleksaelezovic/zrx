const z = @import("zrx");
fn parse(_: u8) error{Bad}!u8 {
    return error.Bad;
}
fn ok(_: error{Bad}!u8) bool {
    return true;
}
fn handle(_: error{Bad}!u8) void {}
test {
    try z.pipe(.{ z.map(parse), z.route(.{z.when(ok, z.forEach(handle))}) }).run(z.fromSlice(&[_]u8{}), .{});
}
