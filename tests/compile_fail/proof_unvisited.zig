const z = @import("zrx");
const p = z.ext.proof;
const math = z.ext.math;

test {
    z.program(z.fromSlice(&[_]u8{}), .{ z.route(.{
        z.when(z.lt(5), .{z.map(p.fits(math.sub(10)))}),
        z.otherwise(.{z.take(1)}),
    }), z.drain() }).run(.{});
}
