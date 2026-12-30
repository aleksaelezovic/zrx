const z = @import("zrx");
const ex = @import("support.zig");

test {
    _ = z.tap(ex.inc).of(u32);
}
