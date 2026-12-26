const z = @import("zrx");

fn open(_: *const u8) u16 {
    return 1;
}
fn read(_: *u16) u8 {
    return 2;
}
fn close(_: anytype) void {}
fn save(_: u8) void {}
test {
    const app = z.provide(z.forEach(save), .{ z.resource(open, close), z.resource(read, close) });
    try z.main(app, z.fromSlice(&[_]u8{}))();
}
