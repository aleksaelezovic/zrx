const z = @import("zrx");

fn first(_: u32) u8 {
    return 1;
}

fn second() u32 {
    return 2;
}

fn release(_: u8, _: *u32) void {}

test {
    const a = z.resource(u8, first, null);
    const b = z.resource(u32, second, release);
    try z.drain().run(z.fromSlice(&[_]u32{1}), .{ a, b });
}
