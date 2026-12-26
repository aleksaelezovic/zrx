const z = @import("zrx");
fn sink(_: u32) void {}
test {
    const p = z.pipe(.{z.provide(z.forEach(sink), .{ z.value(@as(u32, 1)), z.value(@as(u32, 2)) })});
    try z.main(p, z.fromSlice(&[_]u32{}))();
}
