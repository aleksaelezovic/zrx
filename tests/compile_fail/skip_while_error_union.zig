const z = @import("zrx");

fn fail(_: u8) error{Failed}!bool {
    return error.Failed;
}

test {
    try z.run(z.pipe(.{ z.skipWhile(fail), z.drain() }), z.fromSlice("abc"));
}
