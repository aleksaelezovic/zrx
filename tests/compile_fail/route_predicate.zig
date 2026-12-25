const z = @import("zrx");

fn wide(x: u32) u64 {
    return x;
}

test {
    _ = z.route(.{z.when(wide, z.take(1))}).Instance(u32, @TypeOf(z.empty_di), z.End);
}
