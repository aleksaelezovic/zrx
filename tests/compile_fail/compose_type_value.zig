const z = @import("zrx");
const std = @import("std");

test {
    _ = z.compose(.{ .{ z.constant(8), z.ext.collections.itself }, std.math.cast });
}
