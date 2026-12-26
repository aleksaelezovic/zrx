const z = @import("zrx");

test {
    const bad: z.take(1).Instance(u32, @TypeOf(z.empty_di), z.End) = .init(&z.empty_di, .{});
    _ = bad;
}
