const z = @import("zrx");
const std = @import("std");

test {
    const decimal = z.compose(.{ .{ z.constant(u32), z.ext.collections.itself, z.constant(10) }, std.fmt.parseInt });
    _ = z.di.Result("map", decimal, &.{u32});
}
