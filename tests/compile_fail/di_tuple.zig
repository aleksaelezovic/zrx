const z = @import("zrx");

fn save(_: u32) void {}
test {
    try z.run(z.provide(.{ .wrong = @as(u32, 0) }, z.forEach(save)), z.fromSlice(&[_]u32{}));
}
