const z = @import("zrx");

test {
    _ = z.concat(.{ z.fromSlice("ab"), z.range(u16, 0, 2) });
}
