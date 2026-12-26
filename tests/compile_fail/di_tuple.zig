const z = @import("zrx");

fn save(_: u32) void {}
test {
    try z.provide(.{ .wrong = @as(u32, 0) }, z.forEach(save)).run(z.fromSlice(&[_]u32{}));
}
