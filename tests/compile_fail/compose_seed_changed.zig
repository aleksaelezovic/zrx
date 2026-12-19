const z = @import("zrx");
const itself = z.ext.collections.itself;

fn widen(a: anytype) u64 {
    return a;
}

test {
    const f = z.compose(.{ .{ widen, itself }, z.ext.math.sum });
    z.program(z.fromValue(@as(u32, 4)), .{ z.fold(0, f), z.drain() }).run(.{});
}
