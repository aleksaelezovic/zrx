const z = @import("zrx");

fn save(_: u32) void {}

test {
    const body = z.branch(.{z.worker(1, z.forEach(save))});
    try z.concurrent(1, body).run(z.fromSlice(&[_]u32{}), .{@import("std").testing.io});
}
