const z = @import("zrx");

const Unavailable = struct {
    pub const zrx_resource = {};
    pub const Provides = u16;
    pub const needs: []const type = &.{};

    pub fn bind(_: @This(), _: anytype, _: anytype) !void {
        return error.Unavailable;
    }
};

fn ignore(_: anyerror) void {}

test {
    const app = z.program(z.fromValue(@as(u8, 12)), .{
        z.scan(@as(u16, 0), z.ext.math.sum),
        z.filter(z.ge(5)),
        z.ext.proof.assert(z.ge(10)),
        z.drain(),
    });
    z.system(.{app}).run(.{ Unavailable{}, z.rescue(ignore) });
}
