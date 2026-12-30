const z = @import("zrx");

fn ignore(_: anytype) u32 {
    return 0;
}

test {
    _ = z.map(ignore).of(error{Failed}!u32);
}
