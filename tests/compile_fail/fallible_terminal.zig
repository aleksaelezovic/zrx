const z = @import("zrx");

test {
    const sink = z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        pub fn push(_: *Self, _: void, _: void) z.Flow {
            return .done;
        }
        pub fn finish(_: *Self, _: void) error{Failed}!void {
            return error.Failed;
        }
    });
    sink.run(.{});
}
