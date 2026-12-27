const z = @import("zrx");

fn count(n: u8, _: anytype) u8 {
    return n + 1;
}
fn consume(_: u8) void {}

test {
    const item: error{Bad}!u8 = error.Bad;
    try z.run(z.pipe(.{ z.scan(0, count), z.forEach(consume) }), z.fromValue(item));
}
