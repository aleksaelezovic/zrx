const z = @import("zrx");
const ex = @import("support.zig");

test {
    _ = z.filter(ex.inc).of(u32);
}
