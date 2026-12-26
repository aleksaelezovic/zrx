const z = @import("zrx");

fn save(_: u8) void {}
test {
    const p = z.pipe(.{z.provide(.{}, z.forEach(save))});
    _ = p.init(u8, &z.empty_di, z.End{});
}
