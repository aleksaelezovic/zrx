const z = @import("zrx");

fn even(x: u32) bool {
    return x % 2 == 0;
}

test {
    _ = z.route(.{ z.otherwise(z.take(1)), z.when(even, z.take(2)) });
}
