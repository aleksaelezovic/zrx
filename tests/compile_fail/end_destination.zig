const ex = @import("support.zig");

test {
    var out: ex.Report = .{};
    _ = ex.sink.of(u32).init(.{&out}, &out);
}
