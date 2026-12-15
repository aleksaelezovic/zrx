const z = @import("zrx");
const p = z.ext.proof;

test {
    const app = z.program(z.fromValue(@as(u8, 1)), .{
        p.assert(z.any(.{ p.fits(z.ext.math.add(1)), z.ge(0) })),
        z.drain(),
    });
    app.run(.{});
}
