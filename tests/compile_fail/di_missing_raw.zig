const internal = @import("zrx_test");
const z = internal.zrx;

fn map(_: u64, x: u32) u32 {
    return x;
}
test {
    const raw: internal.Instance(z.map(map), u32, @TypeOf(internal.empty), void) = .init(&internal.empty, {});
    _ = raw;
}
