const z = @import("zrx");
const ex = @import("support.zig");

test {
    _ = z.app(.{ z.input(ex.Rows), z.input(ex.Rows), ex.pipeline });
}
