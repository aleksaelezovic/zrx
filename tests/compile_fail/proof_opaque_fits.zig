const z = @import("zrx");
const p = z.ext.proof;
const math = z.ext.math;

fn copy(n: u8) u8 {
    return n;
}

test {
    z.program(z.fromValue(@as(u8, 12)), .{ z.map(copy), z.map(p.fits(math.sub(1))), z.drain() }).run(.{});
}
