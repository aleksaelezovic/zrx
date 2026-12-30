const z = @import("zrx");
const ex = @import("support.zig");
const std = @import("std");

test {
    const make = struct {
        fn open(_: ex.Queue) bool {
            return true;
        }
    }.open;
    var report: ex.Report = .{};
    try z.app(.{ z.resource(make, null), ex.worker, ex.runtime }).run(.{ &report, std.testing.io });
}
