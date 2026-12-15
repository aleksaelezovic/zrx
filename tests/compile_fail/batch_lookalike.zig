const zrx = @import("zrx");

const Fake = struct {
    pub const Item = u8;
    pub const Capacity: usize = 4;

    items: [Capacity]Item,
    len: usize,

    pub fn slice(self: *const @This()) []const Item {
        return self.items[0..self.len];
    }
};

test {
    _ = @TypeOf(zrx.flatten()).Stage(@Tuple(&.{}), Fake).Output;
}
