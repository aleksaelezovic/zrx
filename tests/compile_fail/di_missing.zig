const z = @import("zrx");

fn save(_: u64, _: u32) void {}
test {
    try z.provide(.{}, z.forEach(save)).run(z.fromSlice(&[_]u32{}));
}
