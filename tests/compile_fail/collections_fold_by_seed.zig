const z = @import("zrx");

test {
    try z.program(z.range(u32, 0, 3), .{
        z.ext.collections.foldBy(3, z.ext.collections.itself, -1, z.ext.math.sum),
        z.drain(),
    }).run(.{});
}
