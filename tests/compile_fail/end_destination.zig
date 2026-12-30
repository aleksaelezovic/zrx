const ex = @import("support.zig");

test {
    var out: ex.Report = .{};
    _ = ex.sink.init(u32, .{&out}, &out);
}
