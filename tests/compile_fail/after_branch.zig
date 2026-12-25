const z = @import("zrx");

fn discard(_: u32) void {}

test {
    _ = z.pipe(.{ z.branch(.{z.forEach(discard)}), z.forEach(discard) }).asRoot(u32, &z.empty_di);
}
