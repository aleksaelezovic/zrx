const z = @import("zrx");
fn sink(_: u32) void {}
test {
    const p = z.pipe(.{z.provide(.{ z.value(@as(u32, 1)), z.value(@as(u32, 2)) }, z.forEach(sink))});
    try z.run(p, z.fromSlice(&[_]u32{}));
}
