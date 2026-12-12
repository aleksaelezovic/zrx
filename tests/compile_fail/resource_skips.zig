const zrx = @import("zrx");

const Skips = struct {
    pub const zrx_resource = {};
    pub const Provides = u8;
    pub const needs: []const type = &.{};

    pub fn bind(_: Skips, _: anytype, _: anytype) !void {}
};

test {
    comptime {
        @setEvalBranchQuota(zrx.di.quota);
        zrx.program(zrx.fromValue(true), .{zrx.drain()}).run(.{Skips{}});
    }
}
