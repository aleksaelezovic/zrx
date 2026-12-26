const z = @import("zrx");

fn map(_: u64, x: u32) u32 {
    return x;
}
test {
    const raw: z.map(map).Instance(u32, @TypeOf(z.empty_di), void) = .init(&z.empty_di, {});
    _ = raw;
}
