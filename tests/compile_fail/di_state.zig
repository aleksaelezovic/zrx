const z = @import("zrx");
test {
    const S = z.Stream(struct {
        state: u16,
        pub fn push(_: anytype, _: u32) z.Flow {
            return .more;
        }
    });
    try z.run(S, z.fromValue(@as(u32, 1)));
}
