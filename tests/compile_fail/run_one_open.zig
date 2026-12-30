const z = @import("zrx");
const ex = @import("support.zig");

test {
    z.map(ex.inc).runOne(.{}, 42);
}
