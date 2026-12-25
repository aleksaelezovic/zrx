const z = @import("zrx");

fn save(_: u32) void {}
test {
    try z.forEach(save).run(z.fromSlice(&[_]u32{}), .{ .wrong = @as(u32, 0) });
}
