const internal = @import("zrx_test");
const z = internal.zrx;

fn save(_: u8) void {}
test {
    const p = z.pipe(.{z.provide(z.forEach(save), .{})});
    const instance: internal.Instance(p, u8, void, internal.End) = .init(&internal.empty, .{});
    _ = instance;
}
