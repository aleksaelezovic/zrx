const ex = @import("support.zig");

test {
    ex.sink.of(u32).run(.{});
}
