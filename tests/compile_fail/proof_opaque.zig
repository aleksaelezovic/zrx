const z = @import("zrx");
const p = z.ext.proof;

fn id(n: u8) u8 {
    return n;
}

test {
    z.program(z.fromValue(@as(u8, 12)), .{ z.filter(z.ge(10)), z.map(id), p.assert(z.ge(10)), z.drain() }).run(.{});
}
