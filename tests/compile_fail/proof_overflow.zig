const z = @import("zrx");
const p = z.ext.proof;
const math = z.ext.math;

test {
    z.program(z.fromValue(@as(u8, 5)), .{ z.map(z.compose(.{ math.sub(1), p.fits(math.add(1)) })), z.drain() }).run(.{});
}
