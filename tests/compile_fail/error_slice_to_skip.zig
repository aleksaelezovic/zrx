const z = @import("zrx");
const Result = error{Bad}!u8;
fn consume(_: Result) void {}
test {
    const items = [_]Result{ error.Bad, 1 };
    try z.pipe(.{ z.skip(1), z.forEach(consume) }).run(z.fromSlice(&items), .{});
}
