const z = @import("zrx");

fn double(x: u32) u32 {
    return x * 2;
}

test {
    _ = z.pipe(.{double});
}
