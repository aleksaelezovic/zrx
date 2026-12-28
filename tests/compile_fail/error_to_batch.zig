const z = @import("zrx");

test {
    const item: error{Bad}!u8 = error.Bad;
    try z.run(z.pipe(.{ z.batch(@TypeOf(item), 2), z.drain() }), z.fromValue(item));
}
