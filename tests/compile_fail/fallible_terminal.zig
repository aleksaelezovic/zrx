const z = @import("zrx");

test {
    const sink = z.stream(struct {
        pub const Output = z.End;
        pub fn push(_: *@This(), _: void, _: void) z.Flow {
            return .done;
        }
        pub fn flush(_: *@This(), _: void) error{Failed}!void {
            return error.Failed;
        }
    });
    sink.run(.{});
}
