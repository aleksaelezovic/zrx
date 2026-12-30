const z = @import("zrx");

test {
    _ = z.flatten().of([]const u32).init(.{});
}
