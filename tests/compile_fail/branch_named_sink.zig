const z = @import("zrx");
fn ignore(_: u32) void {}

test {
    _ = z.branch(.{ .first = z.take(1), .ignored = z.forEach(ignore) }).Instance(u32);
}
