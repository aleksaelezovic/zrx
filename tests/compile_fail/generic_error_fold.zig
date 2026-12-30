const z = @import("zrx");

fn ignore(acc: u32, _: anytype) u32 {
    return acc;
}

test {
    _ = z.fold(0, ignore).of(error{Failed}!u32);
}
