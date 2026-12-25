const z = @import("zrx");
fn widen(item: u32) u64 {
    return item;
}

test {
    _ = z.branch(.{ z.take(2), z.map(widen) }).Instance(u32, @TypeOf(z.empty_di), z.End);
}
