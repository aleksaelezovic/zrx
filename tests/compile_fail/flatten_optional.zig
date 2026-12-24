const z = @import("zrx");

const Empty = struct {
    pub const Item = ?[]const u32;

    pub fn run(_: @This(), _: anytype) void {}
};

fn ignore(_: u32) void {}

test {
    z.run(Empty{}, z.pipe(.{ z.flatten(), z.forEach(ignore) }));
}
