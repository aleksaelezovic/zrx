const z = @import("zrx");

fn save(_: u32) void {}
test {
    try z.main(z.provide(z.forEach(save), .{ .wrong = @as(u32, 0) }), z.fromSlice(&[_]u32{}))();
}
