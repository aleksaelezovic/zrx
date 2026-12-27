const z = @import("zrx");

const Source = struct {
    pub const Item = u64;
    pub fn run(_: @This(), ctx: anytype) void {
        _ = ctx.push(ctx.get(u64));
    }
};

fn save(_: u64) void {}

test {
    const sink = z.provide(z.forEach(save), .{z.value(@as(u64, 1))});
    try z.run(z.pipe(.{sink}), z.concat(.{Source{}}));
}
