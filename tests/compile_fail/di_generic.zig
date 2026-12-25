const z = @import("zrx");

fn save(_: anytype, _: u32) void {}
test {
    _ = z.forEach(save);
}
