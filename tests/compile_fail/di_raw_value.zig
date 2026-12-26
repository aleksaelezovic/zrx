const z = @import("zrx");

fn save(_: u8) void {}
test {
    const app = z.provide(z.forEach(save), .{@as(u32, 1)});
    try z.main(app, z.fromSlice(&[_]u8{}))();
}
