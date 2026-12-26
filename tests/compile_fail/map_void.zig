const z = @import("zrx");

fn ignore(_: u32) void {}

test {
    const src = comptime z.fromSlice(&[_]u32{ 1, 2, 3 });
    try z.main(z.pipe(.{ z.map(ignore), z.forEach(ignore) }), src)();
}
