const z = @import("zrx");

test {
    const total = z.compose(.{ .{ z.ext.collections.itself, z.field(.amount) }, z.ext.math.checked.sum });
    const Order = struct { amount: u32 };
    z.program(z.fromValue(Order{ .amount = 1 }), .{ z.fold(0, total), z.drain() }).run(.{});
}
