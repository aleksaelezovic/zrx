const z = @import("zrx");

test {
    try z.concurrent(0, z.drain()).run(z.fromSlice(&[_]u8{1}), .{});
}
