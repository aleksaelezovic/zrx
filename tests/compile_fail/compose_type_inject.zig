const z = @import("zrx");
const std = @import("std");

test {
    _ = z.compose(.{ .{ z.inject, z.ext.collections.itself }, std.math.cast });
}
