const internal = @import("zrx_test");
const z = internal.zrx;

fn save(_: u64, _: u32) void {}
test {
    const bad: internal.Instance(z.forEach(save), u32, @TypeOf(internal.empty), internal.End) = .init(&internal.empty, .{});
    _ = bad;
}
