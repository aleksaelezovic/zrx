const z = @import("zrx");
fn parse(_: u8) error{Bad}!u8 {
    return error.Bad;
}
const sink: z.Pipe = .init(.{ .output = u8, .push = struct {
    fn push(_: *void, _: anytype, _: anytype, _: anytype) void {}
}.push });
test {
    try z.pipe(.{ z.map(parse), sink, z.drain() }).run(z.fromSlice(&[_]u8{}), .{});
}
