const zrx = @import("zrx");

const Cursor = struct {
    pub fn next(_: *@This()) u32 {
        return 1;
    }
};

test {
    zrx.program(zrx.fromValue(Cursor{}), .{
        zrx.map(zrx.reduce(0, zrx.ext.math.sum)),
        zrx.drain(),
    }).run(.{});
}
