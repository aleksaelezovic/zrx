const z = @import("zrx");

fn observe(_: anytype) void {}
fn consume(_: error{Bad}!u8) void {}

test {
    const item: error{Bad}!u8 = error.Bad;
    try z.run(z.pipe(.{ z.tap(observe), z.forEach(consume) }), z.fromValue(item));
}
