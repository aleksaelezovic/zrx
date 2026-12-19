const z = @import("zrx");
const itself = z.ext.collections.itself;

fn add(a: u32, b: u32) u32 {
    return a + b;
}

test {
    const f = z.compose(.{ .{ itself, .{ itself, itself } }, add });
    _ = z.di.signature("test", f, 2);
}
