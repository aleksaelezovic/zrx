const z = @import("zrx");

test {
    _ = z.take(1).asRoot(u32, &z.empty_di);
}
