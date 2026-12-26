const z = @import("zrx");

fn check(_: u16, _: u32) bool {
    return true;
}
fn save(_: u32) void {}
test {
    try z.provide(.{}, z.pipe(.{ z.filter(check), z.forEach(save) })).run(z.fromSlice(&[_]u32{}));
}
