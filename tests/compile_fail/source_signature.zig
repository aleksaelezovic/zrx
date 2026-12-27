const z = @import("zrx");

const Source = struct {
    pub const Item = u8;

    pub fn run(_: @This(), _: anytype, _: anytype) void {}
};

test {
    _ = z.concat(.{Source{}});
}
