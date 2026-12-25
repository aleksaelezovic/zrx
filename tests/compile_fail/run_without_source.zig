const z = @import("zrx");

fn ignore(_: u32) void {}

test {
    z.forEach(ignore).run(&[_]u32{ 1, 2, 3 });
}
