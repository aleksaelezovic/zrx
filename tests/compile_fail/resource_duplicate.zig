const z = @import("zrx");

fn initial() u32 {
    return 1;
}

test {
    try z.drain().run(z.fromSlice(&[_]u32{1}), .{ z.resource(u32, initial, null), @as(u32, 2) });
}
