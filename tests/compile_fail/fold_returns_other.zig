const z = @import("zrx");

fn wide(total: u32, item: u32) u64 {
    return total + item;
}
fn ignore(_: u32) void {}

test {
    const src = z.fromSlice(&[_]u32{ 1, 2, 3 });
    try z.provide(.{}, z.pipe(.{ z.fold(@as(u32, 0), wide), z.forEach(ignore) })).run(src);
}
