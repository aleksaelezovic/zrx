const z = @import("zrx");

fn ignore(_: u32) void {}

test {
    const src = z.fromSlice(&[_]u32{ 1, 2, 3 });
    try z.provide(.{}, z.pipe(.{ z.flatten(), z.forEach(ignore) })).run(src);
}
