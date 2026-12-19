const z = @import("zrx");
const itself = z.ext.collections.itself;

test {
    const f = z.compose(.{ .{ z.ext.proof.fits(z.ext.math.add(1)), itself }, z.ext.math.sum });
    const pair: struct { u32, u32 } = .{ 2, 3 };
    z.program(z.fromValue(pair), .{ z.map(f), z.drain() }).run(.{});
}
