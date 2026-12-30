const z = @import("zrx");

test {
    var owner: z.input(u32) = .{};
    _ = try owner.acquire(.{});
}
