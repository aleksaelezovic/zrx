const z = @import("zrx");

fn fail(_: u32) error{Failed}!bool {
    return error.Failed;
}
fn ignore(_: u32) void {}

test {
    const src = z.fromSlice(&[_]u32{ 1, 2, 3 });
    try z.provide(.{}, z.pipe(.{ z.filter(fail), z.forEach(ignore) })).run(src);
}
