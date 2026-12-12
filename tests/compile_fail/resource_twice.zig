const zrx = @import("zrx");

const Twice = struct {
    pub const zrx_resource = {};
    pub const Provides = u8;
    pub const needs: []const type = &.{};

    pub fn bind(_: Twice, _: anytype, rest: anytype) !void {
        const copy = rest;
        try rest.call(1);
        try copy.call(2);
    }
};

test {
    comptime {
        @setEvalBranchQuota(zrx.di.quota);
        zrx.program(zrx.fromValue(true), .{zrx.drain()}).run(.{Twice{}});
    }
}
