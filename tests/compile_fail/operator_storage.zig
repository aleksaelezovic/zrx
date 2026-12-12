const zrx = @import("zrx");

const Missing = struct {
    pub const zrx_operator = "missing";

    pub fn Stage(comptime _: type, comptime In: type) type {
        return struct {
            pub const Output = zrx.End;
            pub const Storage = [2]In;
        };
    }
};

test {
    zrx.program(zrx.range(u32, 0, 1), .{Missing{}}).run(.{});
}
