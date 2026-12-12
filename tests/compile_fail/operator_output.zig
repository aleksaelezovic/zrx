const zrx = @import("zrx");

const Missing = struct {
    pub const zrx_operator = "missing";

    pub fn Stage(comptime _: type, comptime _: type) type {
        return struct {};
    }
};

test {
    zrx.program(zrx.range(u32, 0, 1), .{Missing{}}).run(.{});
}
