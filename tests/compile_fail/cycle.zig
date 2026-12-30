const z = @import("zrx");

test {
    const Functions = struct {
        fn open(_: u8) u16 {
            return 1;
        }
        fn close(_: u16, _: u8) void {}
        fn other() u8 {
            return 0;
        }
    };
    var owner: z.resources(.{ z.resource(Functions.open, null), z.resource(Functions.other, Functions.close) }) = .{};
    _ = try owner.acquire(.{});
}
