const z = @import("zrx");
const ex = @import("support.zig");
const std = @import("std");

test {
    const Options = struct { queue: ex.Queue };
    var report: ex.Report = .{};
    try z.app(.{ ex.Read(Options), ex.worker, ex.runtime }).run(.{ &report, std.testing.io });
}
