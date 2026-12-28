const z = @import("zrx");

test {
    const Sink = z.Stream(struct {
        pub fn push(_: anytype, _: u8) void {}
    });
    try z.run(Sink, z.fromSlice("abc"));
}
