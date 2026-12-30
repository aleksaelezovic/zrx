const z = @import("zrx");
const ex = @import("support.zig");

test {
    _ = ex.sink.init(void, .{}, {});
}
