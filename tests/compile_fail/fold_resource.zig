const z = @import("zrx");

fn initial() u32 {
    return 0;
}

fn add(sum: u32, item: u32) u32 {
    return sum + item;
}

test {
    _ = z.fold(z.resource(u32, initial, null), add);
}
