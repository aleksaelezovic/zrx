const z = @import("zrx");

fn sum(total: anytype, item: u32) @TypeOf(total) {
    return total + item;
}

test {
    _ = z.fold(0, sum);
}
