const z = @import("zrx");
fn parse(_: u8) error{Bad}!u8 {
    return error.Bad;
}
const sink: z.Pipe = .init(.{ .output = void, .push = struct {
    fn push(_: *void, _: anytype, _: anytype, _: anytype) void {}
}.push });
test {
    try z.pipe(.{ z.map(parse), sink }).run(z.fromSlice(&[_]u8{}), .{});
}
