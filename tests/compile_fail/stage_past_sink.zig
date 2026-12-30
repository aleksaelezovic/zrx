const z = @import("zrx");
const ex = @import("support.zig");

test {
    try z.app(.{z.pipe(.{ ex.pipeline, z.map(ex.inc) })}).run(.{});
}
