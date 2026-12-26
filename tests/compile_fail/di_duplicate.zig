const z = @import("zrx");

fn init() u32 {
    return 7;
}
fn close(_: u32) void {}
fn save(_: u32) void {}
test {
    try z.main(z.provide(z.forEach(save), .{ z.resource(init, close), z.value(@as(u32, 1)) }), z.fromSlice(&[_]u32{}))();
}
