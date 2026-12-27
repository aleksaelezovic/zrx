const z = @import("zrx");

const Cursor = struct {
    pub fn next(_: *@This()) u8 {
        return 1;
    }
};

test {
    var it = Cursor{};
    _ = z.fromIterator(&it);
}
