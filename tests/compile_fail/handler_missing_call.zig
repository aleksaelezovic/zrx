const zrx = @import("zrx");

const Missing = struct {
    pub const zrx_handler = {};
};

test {
    zrx.program(zrx.fromValue(true), .{ zrx.map(Missing), zrx.drain() }).run(.{});
}
