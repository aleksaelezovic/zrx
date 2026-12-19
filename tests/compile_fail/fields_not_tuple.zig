const z = @import("zrx");

test {
    _ = z.fields(.{ .id = .name, .age = .years });
}
