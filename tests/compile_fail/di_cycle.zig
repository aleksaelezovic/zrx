const z = @import("zrx");

fn a(_: u16) u32 {
    return 1;
}
fn b(_: u32) u16 {
    return 2;
}
fn close(_: anytype) void {}
fn save(_: u32) void {}
test {
    try z.main(z.provide(z.forEach(save), .{ z.resource(a, close), z.resource(b, close) }), z.fromSlice(&[_]u32{}))();
}
