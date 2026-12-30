const z = @import("zrx");

test {
    _ = z.stream(struct {
        pub fn push(_: *@This(), _: void, _: void) z.Flow {
            return .done;
        }
    }).init(void, .{}, {});
}
