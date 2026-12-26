const z = @import("zrx");

fn init() u32 {
    return 7;
}
fn close(_: u32) void {}
fn save(_: u32) void {}
test {
    try z.provide(.{ z.resource(init, close), @as(u32, 1) }, z.forEach(save)).run(z.fromSlice(&[_]u32{}));
}
