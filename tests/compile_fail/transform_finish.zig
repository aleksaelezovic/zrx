const z = @import("zrx");

test {
    _ = z.transform(struct {
        pub fn apply(_: *@This(), _: u32) void {}
        pub fn finish(_: *@This()) void {}
    });
}
