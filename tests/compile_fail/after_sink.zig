const z = @import("zrx");

fn double(x: u32) u32 {
    return x * 2;
}
fn ignore(_: u32) void {}

test {
    const src = z.fromSlice(&[_]u32{ 1, 2, 3 });
    z.run(src, z.pipe(.{ z.pipe(.{z.forEach(ignore)}), z.map(double) }));
}
