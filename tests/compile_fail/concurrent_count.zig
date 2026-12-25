const z = @import("zrx");

fn save(_: u32) void {}

test {
    _ = z.concurrent(0, z.forEach(save));
}
