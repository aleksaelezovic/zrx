const z = @import("zrx");

fn ignore(_: anytype) bool {
    return true;
}

test {
    _ = z.filter(ignore).of(error{Failed});
}
