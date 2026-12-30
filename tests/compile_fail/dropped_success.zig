const z = @import("zrx");

test {
    _ = z.terminate().of(error{Failed}!u32);
}
