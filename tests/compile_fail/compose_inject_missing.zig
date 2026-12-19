const z = @import("zrx");
const itself = z.ext.collections.itself;

fn add(a: u32, b: u16, c: u32) u32 {
    return a + b + c;
}

test {
    const f = z.compose(.{ .{ z.constant(1), z.inject, itself }, add });
    z.program(z.fromValue(@as(u32, 4)), .{ z.map(f), z.drain() }).run(.{});
}
