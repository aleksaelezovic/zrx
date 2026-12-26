const z = @import("zrx");
fn id(x: u32) u32 {
    return x;
}
fn sink(_: u64, _: u32) void {}
test {
    const p = z.pipe(.{ z.provide(.{@as(u64, 1)}, z.map(id)), z.forEach(sink) });
    try z.provide(.{}, p).run(z.fromSlice(&[_]u32{}));
}
