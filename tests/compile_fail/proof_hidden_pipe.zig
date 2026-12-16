const z = @import("zrx");
const p = z.ext.proof;

const Hidden = struct {
    pub const zrx_operator = "opaque";
    pub const Stage = @TypeOf(z.pipe(.{p.assert(z.ge(20))})).Stage;
};

test {
    z.program(z.fromValue(@as(u8, 12)), .{ Hidden{}, z.drain() }).run(.{});
}
