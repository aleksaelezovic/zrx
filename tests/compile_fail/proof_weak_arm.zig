const z = @import("zrx");
const p = z.ext.proof;
const math = z.ext.math;

test {
    const app = z.program(z.fromValue(@as(u8, 120)), .{
        z.route(.{ z.when(z.ge(100), .{z.map(p.fits(math.sub(20)))}), z.otherwise(.{z.filter(z.ge(5))}) }),
        p.assert(z.ge(10)),
        z.drain(),
    });
    app.run(.{});
}
