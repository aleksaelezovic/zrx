const z = @import("zrx");

const Row = struct {
    pub const Item = u8;
    pub const Capacity: usize = 2;
    items: [Capacity]Item,
    len: usize,

    pub fn slice(self: *const Row) []const Item {
        return self.items[0..self.len];
    }
};

test {
    const row = Row{ .items = .{ 1, 2 }, .len = 1 };
    try z.run(z.pipe(.{ z.flatten(), z.drain() }), z.fromValue(row));
}
