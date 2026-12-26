const z = @import("zrx");

const H = struct {
    state: struct { value: usize = 1 },
    pub fn apply(_: *@This(), _: u32) void {}
};
test {
    try z.main(z.transform(H), z.fromSlice(&[_]u32{}))();
}
