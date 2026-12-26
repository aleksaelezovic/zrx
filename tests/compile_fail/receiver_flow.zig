const internal = @import("zrx_test");
const z = internal.zrx;

const Receiver = struct {
    pub fn push(_: @This(), _: u8) void {}
};

test {
    var instance: internal.Instance(z.flatten(), [1]u8, void, Receiver) = .init(&internal.empty, .{});
    _ = instance.push(.{1});
    instance.deinit();
}
