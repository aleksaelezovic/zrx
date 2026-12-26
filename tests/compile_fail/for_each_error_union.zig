const z = @import("zrx");

fn fail(_: u32) error{Failed}!void {
    return error.Failed;
}

test {
    const src = comptime z.fromSlice(&[_]u32{ 1, 2, 3 });
    try z.main(z.forEach(fail), src)();
}
