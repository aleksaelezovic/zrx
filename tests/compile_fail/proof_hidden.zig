const z = @import("zrx");
const p = z.ext.proof;
const math = z.ext.math;

test {
    z.program(z.fromValue(@as(u8, 1)), .{ z.filter(z.compose(.{ p.fits(math.add(1)), z.ge(0) })), z.drain() }).run(.{});
}
