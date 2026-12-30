const ex = @import("support.zig");

test {
    _ = ex.pipeline.of(u32);
}
