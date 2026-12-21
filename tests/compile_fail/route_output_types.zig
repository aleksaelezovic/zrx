const std = @import("std");
const z = @import("zrx");

fn positive(item: u32) bool {
    return item > 0;
}
fn widen(item: u32) u64 {
    return item;
}

test {
    const cases = z.route(.{
        z.when(positive, z.queue(1, z.take(2))),
        z.otherwise(z.map(widen)),
    });
    try z.pipe(.{ cases, z.drain() }).run(z.fromSlice(&[_]u32{3}), .{std.testing.io});
}
