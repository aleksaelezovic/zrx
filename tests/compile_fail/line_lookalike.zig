const zrx = @import("zrx");

const Fake = struct {
    bytes: [4]u8,
    len: usize,

    pub fn text(self: *const @This()) []const u8 {
        return self.bytes[0..self.len];
    }
};

test {
    _ = zrx.di.Result("map", zrx.ext.text.toUpper, &.{Fake});
}
