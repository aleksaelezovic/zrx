const z = @import("zrx");

test {
    _ = z.inject(u32, .{ @as(u32, 1), @as(u32, 2) });
}
