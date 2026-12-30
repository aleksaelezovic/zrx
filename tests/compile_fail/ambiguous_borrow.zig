const z = @import("zrx");

test {
    var n: u32 = 1;
    var tuple = .{ n, &n };
    _ = z.inject(*const u32, &tuple);
}
