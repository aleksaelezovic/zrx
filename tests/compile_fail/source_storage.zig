const z = @import("zrx");

const Source = struct {
    pub const Item = u8;
    pub fn run(_: @This(), ctx: anytype) void {
        _ = ctx.scope;
    }
};

fn save(_: u8) void {}

test {
    try z.run(z.forEach(save), Source{});
}
