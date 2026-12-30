const z = @import("zrx");

test {
    _ = z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        pub fn push(_: *Self, _: void, _: void) !z.Flow {
            return .done;
        }
    }).of(void).init(.{}, {});
}
