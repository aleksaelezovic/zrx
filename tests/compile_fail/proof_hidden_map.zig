const z = @import("zrx");
const p = z.ext.proof;
const math = z.ext.math;

const Hidden = struct {
    pub const zrx_operator = "opaque";
    pub const Stage = @TypeOf(z.map(p.fits(math.add(1)))).Stage;
};

test {
    z.program(z.fromValue(@as(u8, 12)), .{ Hidden{}, z.drain() }).run(.{});
}
