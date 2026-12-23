const z = @import("zrx");
const bad: z.Pipe = .init(.{ .output = void, .push = struct {
    fn push(_: *void, _: z.Step(u8), _: anytype, _: anytype) error{Failed}!void {
        return error.Failed;
    }
}.push });
test {
    try bad.run(z.fromSlice(&[_]u8{}), .{@import("std").testing.io});
}
