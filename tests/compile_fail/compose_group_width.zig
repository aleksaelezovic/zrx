const z = @import("zrx");
const itself = z.ext.collections.itself;

test {
    const f = z.compose(.{ .{ itself, itself }, z.ext.math.sum });
    const triple: struct { u32, u32, u32 } = .{ 2, 3, 4 };
    z.program(z.fromValue(triple), .{ z.map(f), z.drain() }).run(.{});
}
