const z = @import("zrx");

fn wide(total: u32, item: u32) u64 {
    return total + item;
}
fn ignore(_: u32) void {}

test {
    const src = comptime z.fromSlice(&[_]u32{ 1, 2, 3 });
    try z.main(z.pipe(.{ z.fold(@as(u32, 0), wide), z.forEach(ignore) }), src)();
}
