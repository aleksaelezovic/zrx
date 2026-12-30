const z = @import("zrx");

test {
    const F = struct {
        fn plus(acc: anytype, x: u32) u32 {
            return acc + x;
        }
    };
    _ = z.fold(0, F.plus).of(u32);
}
