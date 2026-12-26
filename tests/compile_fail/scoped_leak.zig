const z = @import("zrx");
fn id(x: u32) u32 {
    return x;
}
fn sink(_: u64, _: u32) void {}
test {
    const p = z.pipe(.{ z.provide(z.map(id), .{z.value(@as(u64, 1))}), z.forEach(sink) });
    try z.main(p, z.fromSlice(&[_]u32{}))();
}
