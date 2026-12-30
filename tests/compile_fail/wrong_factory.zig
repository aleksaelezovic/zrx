const z = @import("zrx");

test {
    const Factory = struct {
        fn make(_: type, comptime _: anytype) type {
            return struct {
                const Self = @This();
                pub const Output = z.End;
                pub fn push(_: *Self, _: u32, _: void) z.Flow {
                    return .done;
                }
            };
        }
    };
    _ = z.genericStream(Factory.make, .{}).of(u8);
}
