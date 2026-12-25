const z = @import("zrx");

fn save(_: u64, _: u32) void {}
test {
    _ = z.forEach(save).asRoot(u32, &z.empty_di);
}
