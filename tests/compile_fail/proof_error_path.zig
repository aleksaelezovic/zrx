const z = @import("zrx");
const p = z.ext.proof;

fn fallback(_: z.Failed(error{Bad}, u8)) u8 {
    return 0;
}

test {
    z.program(z.fromValue(@as(u8, 12)), .{
        z.recover(error{Bad}, .{ z.map(fallback), p.assert(z.ge(1)), z.drain() }),
        z.map(z.require(z.ge(1), error.Bad)),
        z.drain(),
    }).run(.{});
}
