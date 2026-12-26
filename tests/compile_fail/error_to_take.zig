const z = @import("zrx");

fn parse(_: u32) error{Bad}!u8 {
    return error.Bad;
}
fn consume(_: error{Bad}!u8) void {}

test {
    const src = z.fromSlice(&[_]u32{ 1, 2, 3 });
    try z.provide(.{}, z.pipe(.{ z.map(parse), z.take(1), z.forEach(consume) })).run(src);
}
