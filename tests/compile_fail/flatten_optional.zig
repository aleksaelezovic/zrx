const z = @import("zrx");

const Empty = struct {
    pub const Item = ?[]const u32;

    pub fn run(_: @This(), _: anytype) void {}
};

fn ignore(_: u32) void {}

test {
    try z.provide(.{}, z.pipe(.{ z.flatten(), z.forEach(ignore) })).run(Empty{});
}
