const z = @import("zrx");

fn double(x: u32) u32 {
    return x * 2;
}

test {
    const src = comptime z.fromSlice(&[_]u32{ 1, 2, 3 });
    try z.main(z.forEach(double), src)();
}
