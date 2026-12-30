const z = @import("zrx");

test {
    const n: u32 = 1;
    _ = z.inject(*u32, .{&n});
}
