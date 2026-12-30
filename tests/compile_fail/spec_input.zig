const z = @import("zrx");
test {
    _ = z.stream(struct {
        const Self = @This();
        pub const Input = u8;
        pub const Output = z.End;
        pub fn push(_: *Self, _: u32, _: void) z.Flow {
            return .done;
        }
    }).of(u32).init(.{}, {});
}
