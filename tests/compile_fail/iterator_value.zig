const std = @import("std");
const z = @import("zrx");

test {
    _ = z.fromIterator(std.mem.tokenizeScalar(u8, "a b", ' '));
}
