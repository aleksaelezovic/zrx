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
    try z.run(z.provide(.{ z.resource(a, close), z.resource(b, close) }, z.forEach(save)), z.fromSlice(&[_]u32{}));
}
