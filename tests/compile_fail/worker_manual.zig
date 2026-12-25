const z = @import("zrx");

fn save(_: u32) void {}

test {
    _ = z.worker(1, z.forEach(save)).asRoot(u32, &z.empty_di);
}
