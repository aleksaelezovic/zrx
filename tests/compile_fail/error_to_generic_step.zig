const z = @import("zrx");
fn parse(_: u8) error{Bad}!u8 {
    return error.Bad;
}
const sink: z.Pipe = .step(.{ .step = struct {
    fn apply(_: *void, _: anytype, _: anytype) void {}
}.apply });
test {
    try z.pipe(.{ z.map(parse), sink }).run(z.fromSlice(&[_]u8{}), .{});
}
