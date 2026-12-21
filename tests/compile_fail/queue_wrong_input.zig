const std = @import("std");
const z = @import("zrx");

fn length(item: []const u8) usize {
    return item.len;
}

test {
    const p = z.pipe(.{ z.queue(2, z.map(length)), z.drain() });
    try p.run(z.fromSlice(&[_]u32{3}), .{std.testing.io});
}
