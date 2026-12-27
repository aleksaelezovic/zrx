const z = @import("zrx");

fn fail(_: u32) error{Failed}!void {
    return error.Failed;
}

fn ignore(_: u32) void {}

test {
    const src = comptime z.fromSlice(&[_]u32{ 1, 2, 3 });
    try z.main(z.pipe(.{ z.tap(fail), z.forEach(ignore) }), src)();
}
