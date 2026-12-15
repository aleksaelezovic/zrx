const z = @import("zrx");
const p = z.ext.proof;

fn always(_: u8) bool {
    return true;
}

test {
    z.program(z.fromValue(@as(u8, 1)), .{ p.assert(always), z.drain() }).run(.{});
}
