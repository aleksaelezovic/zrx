const z = @import("zrx");

test {
    _ = z.stream(struct {
        pub const Output = z.End;
        pub fn push(_: *@This(), _: void, _: void) !z.Flow {
            return .done;
        }
    }).init(void, .{}, {});
}
