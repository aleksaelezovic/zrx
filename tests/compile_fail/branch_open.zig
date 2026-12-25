const z = @import("zrx");

fn discard(_: u32) void {}

test {
    _ = z.branch(.{ z.forEach(discard), z.take(1) }).asRoot(u32, &z.empty_di);
}
