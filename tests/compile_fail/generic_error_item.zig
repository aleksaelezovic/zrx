const z = @import("zrx");

test {
    const F = struct {
        fn ignore(_: anytype) void {}
    };
    _ = z.tap(F.ignore).of(error{Failed}!u32);
}
