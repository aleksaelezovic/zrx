const z = @import("zrx");

fn save(_: u32) void {}

test {
    try z.worker(1, z.forEach(save)).run(z.fromSlice(&[_]u32{}), .{});
}
