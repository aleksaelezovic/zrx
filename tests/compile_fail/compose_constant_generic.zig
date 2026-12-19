const z = @import("zrx");
const itself = z.ext.collections.itself;

test {
    const f = z.compose(.{ .{ z.constant(1), itself }, z.ext.math.sum });
    z.program(z.fromValue(@as(u32, 4)), .{ z.map(f), z.drain() }).run(.{});
}
