const z = @import("zrx");
const itself = z.ext.collections.itself;

fn add(a: anytype, b: u32) u32 {
    return a + b;
}

test {
    const f = z.compose(.{ .{ z.inject, itself }, add });
    z.program(z.fromValue(@as(u32, 4)), .{ z.map(f), z.drain() }).run(.{@as(u32, 1)});
}
