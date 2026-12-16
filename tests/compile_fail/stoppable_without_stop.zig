const std = @import("std");
const zrx = @import("zrx");

test {
    _ = zrx.stoppable(zrx.range(u32, 0, 1), std.testing.io);
}
