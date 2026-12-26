const z = @import("zrx");
fn sink(_: u32) void {}
test {
    const p = z.pipe(.{z.provide(.{ @as(u32, 1), @as(u32, 2) }, z.forEach(sink))});
    try z.provide(.{}, p).run(z.fromSlice(&[_]u32{}));
}
