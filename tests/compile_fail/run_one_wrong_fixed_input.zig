const ex = @import("support.zig");

test {
    ex.sink.runOne(.{}, "bad");
}
