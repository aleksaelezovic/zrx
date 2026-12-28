const z = @import("zrx");

fn ignore(_: u32) void {}

test {
    try z.run(z.forEach(ignore), &[_]u32{ 1, 2, 3 });
}
