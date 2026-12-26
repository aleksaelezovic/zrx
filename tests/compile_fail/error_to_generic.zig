const z = @import("zrx");

fn parse(_: u32) error{Bad}!u8 {
    return error.Bad;
}
fn ignore(_: anytype) void {}

test {
    const src = z.fromSlice(&[_]u32{ 1, 2, 3 });
    try z.provide(.{}, z.pipe(.{ z.map(parse), z.forEach(ignore) })).run(src);
}
