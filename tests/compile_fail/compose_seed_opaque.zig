const z = @import("zrx");
const itself = z.ext.collections.itself;

fn add(a: anytype, b: u32) @TypeOf(a) {
    return a + b;
}

test {
    const f = z.compose(.{ .{ itself, itself }, add });
    z.program(z.fromValue(@as(u32, 4)), .{ z.fold(0, f), z.drain() }).run(.{});
}
