const z = @import("zrx");
const ex = @import("support.zig");
const std = @import("std");

test {
    var report: ex.Report = .{};
    try z.app(.{ ex.Read(*const ex.Queue), ex.worker, ex.runtime }).run(.{ &report, std.testing.io });
}
