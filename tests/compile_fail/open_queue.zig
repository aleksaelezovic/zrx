const z = @import("zrx");
fn constant(_: anytype) u8 {
    return 0;
}
test {
    try z.pipe(.{ z.queue(1), z.map(constant) }).run(z.fromSlice(&[_]u8{}), .{@import("std").testing.io});
}
