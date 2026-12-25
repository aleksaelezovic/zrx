const z = @import("zrx");
const std = @import("std");

fn save(_: void) void {}

test {
    try z.worker(1, z.forEach(save)).run(z.fromSlice(&[_]void{{}}), .{std.testing.io});
}
