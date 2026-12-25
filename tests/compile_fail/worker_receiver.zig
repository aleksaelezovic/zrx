const z = @import("zrx");

test {
    const Sink = struct {
        pub fn push(_: @This(), _: u32) z.Flow {
            return .more;
        }
    };
    _ = z.worker(1, z.take(3)).asRootWithReceiver(u32, &z.empty_di, Sink{});
}
