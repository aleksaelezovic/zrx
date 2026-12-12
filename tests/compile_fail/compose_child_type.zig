const zrx = @import("zrx");

fn widen(value: u64) u64 {
    return value;
}

test {
    const work = zrx.compose(.{ zrx.constant(@as(u32, 1)), widen });
    zrx.program(zrx.fromValue(true), .{ zrx.map(work), zrx.drain() }).run(.{});
}
