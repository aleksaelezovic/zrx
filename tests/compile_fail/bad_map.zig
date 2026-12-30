const z = @import("zrx");

test {
    const F = struct {
        fn ignore(_: u32) void {}
    };
    _ = z.map(F.ignore).of(u32);
}
