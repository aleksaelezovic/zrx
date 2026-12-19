const z = @import("zrx");
const Order = struct { id: u32 };

test {
    const total = z.compose(.{ .{ z.ext.collections.itself, z.field(.amount) }, z.ext.math.sum });
    z.program(z.fromValue(Order{ .id = 1 }), .{ z.fold(0, total), z.drain() }).run(.{});
}
