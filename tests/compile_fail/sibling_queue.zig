const z = @import("zrx");
const ex = @import("support.zig");
const std = @import("std");

test {
    const other = z.app(.{ex.Read(ex.Queue)});
    var report: ex.Report = .{};
    try z.app(.{ other, ex.worker, ex.runtime }).run(.{ &report, std.testing.io });
}
