const zrx = @import("zrx");

const Text = struct {
    pub fn text(comptime _: *const Text) []const u8 {
        return "7";
    }
};

test {
    const c = zrx.ext.collections;
    zrx.program(zrx.fromValue(Text{}), .{ c.sorted(1, c.ascending(c.itself)), zrx.drain() }).run(.{});
}
