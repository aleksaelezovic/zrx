const z = @import("zrx");

fn init() u32 {
    return 7;
}
fn close(_: u32) void {}
fn save(_: u32) void {}
test {
    try z.forEach(save).run(z.fromSlice(&[_]u32{}), .{ z.resource(init, close), @as(u32, 1) });
}
