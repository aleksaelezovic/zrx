const z = @import("zrx");
const std = @import("std");

fn save(_: u64, _: u32) void {}

test {
    try z.worker(4, z.forEach(save)).run(z.fromSlice(&[_]u32{}), .{std.testing.io});
}
