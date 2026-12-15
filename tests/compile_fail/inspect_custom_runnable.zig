const zrx = @import("zrx");

const Custom = struct {
    pub const zrx_program = @TypeOf(zrx.program(zrx.fromValue(@as(u8, 1)), .{zrx.drain()})).zrx_program;
    pub const zrx_own = {};

    source: @TypeOf(zrx.fromValue(@as(u8, 1))),
    pipe: @TypeOf(zrx.pipe(.{zrx.drain()})),

    pub fn run(_: @This(), _: anytype) void {}
};

test {
    const custom: Custom = .{ .source = zrx.fromValue(@as(u8, 1)), .pipe = zrx.pipe(.{zrx.drain()}) };
    _ = zrx.inspect(custom);
}
