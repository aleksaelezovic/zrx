const z = @import("zrx");

fn discard(_: u32) void {}

test {
    const bad: z.pipe(.{ z.branch(.{z.forEach(discard)}), z.forEach(discard) }).Instance(u32, @TypeOf(z.empty_di), z.End) = try .init(&z.empty_di, .{});
    _ = bad;
}
