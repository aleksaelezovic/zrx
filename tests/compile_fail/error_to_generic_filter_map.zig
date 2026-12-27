const z = @import("zrx");

fn drop(_: anytype) ?u8 {
    return null;
}

test {
    const item: error{Bad}!u8 = error.Bad;
    try z.run(z.pipe(.{ z.filterMap(drop), z.drain() }), z.fromValue(item));
}
