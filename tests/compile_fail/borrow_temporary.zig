const z = @import("zrx");

test {
    _ = z.inject(*const u32, .{@as(u32, 1)});
}
