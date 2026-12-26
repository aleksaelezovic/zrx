const z = @import("zrx");

fn ignore(_: u32) void {}

test {
    try z.main(z.forEach(ignore), &[_]u32{ 1, 2, 3 })();
}
