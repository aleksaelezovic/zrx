const z = @import("zrx");

test {
    var owner: z.resources(.{}) = .{};
    _ = try owner.acquire(.{@as(u32, 1)});
}
