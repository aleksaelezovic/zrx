const z = @import("zrx");

const Invalid = struct {
    pub fn apply(_: *@This(), x: u32) u32 {
        return x;
    }
};
fn ignore(_: u32) void {}

test {
    const src = z.fromSlice(&[_]u32{ 1, 2, 3 });
    try z.provide(.{}, z.pipe(.{ z.transform(Invalid), z.forEach(ignore) })).run(src);
}
