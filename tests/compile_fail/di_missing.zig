const z = @import("zrx");

fn save(_: u64, _: u32) void {}
test {
    try z.run(z.forEach(save), z.fromSlice(&[_]u32{}));
}
