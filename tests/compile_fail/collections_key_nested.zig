const zrx = @import("zrx");

const Key = struct { data: ?[1]error{Missing}![]const u8 };

test {
    const c = zrx.ext.collections;
    zrx.program(zrx.fromValue(Key{ .data = null }), .{ c.distinct(1, c.itself), zrx.drain() }).run(.{});
}
