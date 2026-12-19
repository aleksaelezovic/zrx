const z = @import("zrx");
const itself = z.ext.collections.itself;

test {
    const f = z.compose(.{ .{ z.constant(@as(u32, 1)), itself }, z.ext.math.sum });
    z.program(z.fromValue(@as(u32, 4)), .{ z.fold(0, f), z.drain() }).run(.{});
}
