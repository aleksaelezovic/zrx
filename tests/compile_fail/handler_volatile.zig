const zrx = @import("zrx");

fn length(bytes: []const u8) usize {
    return bytes.len;
}

test {
    _ = zrx.di.Result("map", length, &.{[]volatile u8});
}
