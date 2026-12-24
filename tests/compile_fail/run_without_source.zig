const z = @import("zrx");

fn ignore(_: u32) void {}

test {
    z.run(&[_]u32{ 1, 2, 3 }, z.forEach(ignore));
}
