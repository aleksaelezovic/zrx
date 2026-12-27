const z = @import("zrx");

fn keep(_: anytype) bool {
    return true;
}
fn consume(_: error{Bad}!u8) void {}

test {
    const item: error{Bad}!u8 = error.Bad;
    try z.run(z.pipe(.{ z.takeWhile(keep), z.forEach(consume) }), z.fromValue(item));
}
