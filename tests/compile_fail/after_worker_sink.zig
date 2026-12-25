const z = @import("zrx");
const std = @import("std");

fn save(_: u32) void {}

test {
    const p = z.pipe(.{ z.worker(1, z.forEach(save)), z.take(1) });
    try p.run(z.fromSlice(&[_]u32{}), .{std.testing.io});
}
