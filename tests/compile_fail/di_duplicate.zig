const z = @import("zrx");

fn init() u32 {
    return 7;
}
fn close(_: u32) void {}
fn save(_: u32) void {}
test {
    try z.run(z.provide(.{ z.resource(init, close), z.value(@as(u32, 1)) }, z.forEach(save)), z.fromSlice(&[_]u32{}));
}
