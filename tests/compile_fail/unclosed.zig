const z = @import("zrx");
const ex = @import("support.zig");

test {
    _ = z.app(.{ex.source});
}
