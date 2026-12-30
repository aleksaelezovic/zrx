const z = @import("zrx");
const ex = @import("support.zig");

test {
    z.pipe(.{ z.map(ex.inc), ex.sink }).runOne(.{}, "bad");
}
