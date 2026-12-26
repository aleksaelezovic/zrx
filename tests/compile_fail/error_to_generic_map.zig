const z = @import("zrx");

fn parse(_: u32) error{Bad}!u8 {
    return error.Bad;
}
fn constant(_: anytype) u32 {
    return 0;
}
fn ignore(_: u32) void {}

test {
    const src = z.fromSlice(&[_]u32{ 1, 2, 3 });
    try z.provide(.{}, z.pipe(.{ z.map(parse), z.map(constant), z.forEach(ignore) })).run(src);
}
