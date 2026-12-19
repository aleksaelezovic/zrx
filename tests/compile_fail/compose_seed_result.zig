const z = @import("zrx");
const itself = z.ext.collections.itself;

test {
    const f = z.compose(.{ .{ itself, itself }, z.ext.math.sum, z.gt(0) });
    z.program(z.fromValue(@as(u32, 4)), .{ z.fold(0, f), z.drain() }).run(.{});
}
