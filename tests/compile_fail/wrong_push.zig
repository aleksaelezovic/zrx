const z = @import("zrx");
fn make(In: type, comptime _: anytype) type {
    return struct {
        pub const Input = In;
        pub const Output = z.End;
        pub fn push(_: *@This(), _: u8, _: void) z.Flow {
            return .done;
        }
    };
}
test {
    _ = z.genericStream(make, .{}).init(u32, .{}, {});
}
