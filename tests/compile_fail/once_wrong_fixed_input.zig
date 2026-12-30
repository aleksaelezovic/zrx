const ex = @import("support.zig");

test {
    ex.sink.once(.{}, "bad");
}
