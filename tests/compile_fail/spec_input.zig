const z = @import("zrx");
test {
    _ = z.stream(struct {
        pub const Input = u8;
        pub const Output = z.End;
        pub fn push(_: *@This(), _: u32, _: void) z.Flow {
            return .done;
        }
    }).init(u32, .{}, {});
}
