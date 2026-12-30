const z = @import("zrx");
const ex = @import("support.zig");

test {
    _ = z.map(ex.inc).of(u8);
}
