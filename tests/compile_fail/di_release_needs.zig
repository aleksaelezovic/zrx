const z = @import("zrx");

fn open() u32 {
    return 7;
}
fn close(_: u16, _: u32) void {}
fn save(_: u32) void {}
test {
    try z.forEach(save).run(z.fromSlice(&[_]u32{}), .{z.resource(open, close)});
}
