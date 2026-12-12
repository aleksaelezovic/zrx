const zrx = @import("zrx");

const Returns = struct {
    pub const zrx_handler = {};

    pub fn call(_: anytype, _: anytype) u8 {
        return 1;
    }
};

test {
    zrx.program(zrx.fromValue(true), .{zrx.drain()}).run(.{zrx.rescue(Returns)});
}
