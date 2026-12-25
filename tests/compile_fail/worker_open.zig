const z = @import("zrx");
const std = @import("std");

test {
    try z.worker(1, .{}).run(z.fromSlice(&[_]u32{}), .{std.testing.io});
}
