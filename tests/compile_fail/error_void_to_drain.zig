const z = @import("zrx");
fn write(_: u8) error{Full}!void {
    return error.Full;
}
test {
    try z.pipe(.{ z.map(write), z.drain() }).run(z.fromSlice(&[_]u8{}), .{@import("std").testing.io});
}
