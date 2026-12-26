const internal = @import("zrx_test");
const z = internal.zrx;

test {
    const bad: internal.Instance(z.take(1), u32, @TypeOf(internal.empty), internal.End) = .init(&internal.empty, .{});
    _ = bad;
}
