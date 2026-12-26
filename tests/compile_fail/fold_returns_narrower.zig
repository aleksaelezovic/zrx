const z = @import("zrx");

fn narrow(_: u32, item: u16) u16 {
    return item;
}
fn ignore(_: u32) void {}

test {
    const src = comptime z.fromSlice(&[_]u16{ 1, 2, 3 });
    try z.main(z.pipe(.{ z.fold(@as(u32, 0), narrow), z.forEach(ignore) }), src)();
}
