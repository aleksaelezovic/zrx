const z = @import("zrx");

test {
    try z.pipe(.{ z.queue(1), z.drain() }).run(z.fromSlice(&[_]u8{1}), .{});
}
