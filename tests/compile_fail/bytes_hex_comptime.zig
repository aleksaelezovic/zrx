const zrx = @import("zrx");

const Text = struct {
    pub fn text(comptime _: *const Text) []const u8 {
        return "7";
    }
};

test {
    zrx.program(zrx.fromValue(Text{}), .{ zrx.map(zrx.ext.bytes.hex(.lower)), zrx.drain() }).run(.{});
}
