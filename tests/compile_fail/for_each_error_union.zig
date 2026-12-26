const z = @import("zrx");

fn fail(_: u32) error{Failed}!void {
    return error.Failed;
}

test {
    const src = z.fromSlice(&[_]u32{ 1, 2, 3 });
    try z.provide(.{}, z.forEach(fail)).run(src);
}
