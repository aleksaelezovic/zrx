const z = @import("zrx");

test {
    const sink = z.stream(struct {
        const Self = @This();
        pub const Output = z.End;

        pub fn push(_: *Self, _: void, _: void) z.Flow {
            return .more;
        }

        pub fn flush(_: *Self, _: void) void {}
    });
    sink.run(.{});
}
