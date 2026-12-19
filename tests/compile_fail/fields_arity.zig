const z = @import("zrx");

test {
    _ = z.di.signature("fold", z.fields(.{ .id, .age }), 2);
}
