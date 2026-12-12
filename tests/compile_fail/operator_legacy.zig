const zrx = @import("zrx");

const Old = struct {
    pub const zrx_operator = {};
    pub const name = "old";

    pub fn Out(comptime _: type, comptime In: type) type {
        return In;
    }

    pub fn Stage(comptime _: type, comptime _: type) type {
        return struct {};
    }
};

test {
    zrx.program(zrx.range(u32, 0, 1), .{ Old{}, zrx.drain() }).run(.{});
}
