const z = @import("zrx");

fn save(_: u8) void {}
test {
    const app = z.provide(.{@as(u32, 1)}, z.forEach(save));
    try z.run(app, z.fromSlice(&[_]u8{}));
}
