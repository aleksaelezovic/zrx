const z = @import("zrx");

const Invalid = struct {
    pub fn apply(_: *@This(), _: u32) z.Emit(u32) {
        return .skip;
    }
    pub fn finish(_: *@This()) z.Emit(u64) {
        return .skip;
    }
};
fn ignore(_: u32) void {}

test {
    const src = z.fromSlice(&[_]u32{ 1, 2, 3 });
    z.run(src, z.pipe(.{ z.transform(Invalid), z.forEach(ignore) }));
}
