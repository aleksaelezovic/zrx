const z = @import("zrx");

test {
    const R = struct {
        fn open() u32 {
            return 0;
        }
        fn close(_: u32) !void {}
    };
    _ = z.resource(R.open, R.close);
}
