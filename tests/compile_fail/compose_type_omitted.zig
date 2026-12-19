const z = @import("zrx");
const std = @import("std");

test {
    _ = z.compose(.{ .{ z.ext.collections.itself, z.constant(10) }, std.fmt.parseInt });
}
