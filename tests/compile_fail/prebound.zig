const z = @import("zrx");
const ex = @import("support.zig");

test {
    _ = z.app(.{z.pipe(.{ z.map(ex.inc), ex.sink }).of(u32)});
}
