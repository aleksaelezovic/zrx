const z = @import("zrx");
fn make(In: type, comptime _: anytype) type {
    return struct {
        const Self = @This();
        pub const Input = In;
        pub const Output = z.End;
        pub fn push(_: *Self, _: u8, _: void) z.Flow {
            return .done;
        }
    };
}
test {
    _ = z.genericStream(make, .{}).of(u32).init(.{}, {});
}
