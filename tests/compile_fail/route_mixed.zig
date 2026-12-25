const z = @import("zrx");

fn even(x: u32) bool {
    return x % 2 == 0;
}
fn wide(x: u32) u64 {
    return x;
}

test {
    _ = z.route(.{ z.when(even, z.take(1)), z.otherwise(z.map(wide)) }).Instance(u32, @TypeOf(z.empty_di), z.End);
}
