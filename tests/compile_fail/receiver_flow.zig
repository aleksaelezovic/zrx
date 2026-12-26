const z = @import("zrx");

const Receiver = struct {
    pub fn push(_: @This(), _: u8) void {}
};

test {
    var instance = z.flatten().init([1]u8, &z.empty_di, Receiver{});
    _ = instance.push(.{1});
    instance.deinit();
}
