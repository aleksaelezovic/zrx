const z = @import("zrx");
const ex = @import("support.zig");

test {
    _ = z.pipe(.{ ex.source, ex.source }).of(void);
}
