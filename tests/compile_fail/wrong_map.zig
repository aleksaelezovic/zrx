const z = @import("zrx");
fn widen(n: u8) u32 {
    return n;
}
test {
    _ = z.map(widen).of(u32).init(.{}, {});
}
