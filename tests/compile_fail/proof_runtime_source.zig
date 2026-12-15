const z = @import("zrx");
const p = z.ext.proof;

test {
    var input = [_]u8{12};
    const app = z.program(z.fromSlice(&input), .{ p.assert(z.ge(5)), z.drain() });
    app.run(.{});
}
