const z = @import("zrx");
fn write(_: u8) error{Full}!void {
    return error.Full;
}
test {
    try z.map(write).run(z.fromSlice(&[_]u8{}), .{@import("std").testing.io});
}
