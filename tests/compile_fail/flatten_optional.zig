const z = @import("zrx");

const Source = struct {
    pub const Item = ?[]const u32;

    pub fn run(_: @This(), ctx: anytype) void {
        _ = ctx.push(null);
    }
};

fn ignore(_: u32) void {}

test {
    try z.run(z.pipe(.{ z.flatten(), z.forEach(ignore) }), Source{});
}
