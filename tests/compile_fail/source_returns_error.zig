const z = @import("zrx");
const Source = struct {
    pub const Item = u8;
    pub fn run(_: @This(), _: anytype) error{Broken}!void {
        return error.Broken;
    }
};
fn save(_: u8) void {}
test {
    try z.provide(.{}, z.forEach(save)).run(Source{});
}
