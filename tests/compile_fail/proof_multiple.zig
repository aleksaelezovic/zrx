const z = @import("zrx");
const p = z.ext.proof;

test {
    z.program(z.fromValue(@as(u8, 1)), .{ p.assert(z.ge(3)), p.assert(z.le(20)), z.drain() }).run(.{});
}
