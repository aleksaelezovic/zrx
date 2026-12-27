const z = @import("zrx");
const Invalid = struct {
    pub const Key = struct {};
    pub fn reader(_: *@This(), _: []u8) u8 {
        return 0;
    }
};
test {
    _ = z.reader(Invalid, 8);
}
