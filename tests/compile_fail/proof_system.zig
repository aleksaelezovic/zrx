const z = @import("zrx");
const p = z.ext.proof;

test {
    const app = z.program(z.fromValue(@as(u8, 99)), .{z.branch(.{
        .{ z.filter(z.ge(5)), p.assert(z.ge(10)), z.drain() },
        .{ z.filter(z.ge(10)), p.assert(z.ge(10)), z.drain() },
    })});
    z.system(.{z.system(.{app})}).run(.{});
}
