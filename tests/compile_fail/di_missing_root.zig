const z = @import("zrx");

fn save(_: u64, _: u32) void {}
test {
    const bad: z.forEach(save).Instance(u32, @TypeOf(z.empty_di), z.End) = try .init(&z.empty_di, .{});
    _ = bad;
}
