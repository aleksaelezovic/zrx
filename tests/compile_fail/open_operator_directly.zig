const z = @import("zrx");

test {
    const E = struct {
        fn value(_: void) u32 {
            return 1;
        }
    };
    z.map(E.value).run(.{});
}
