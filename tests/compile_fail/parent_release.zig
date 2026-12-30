const z = @import("zrx");
const ex = @import("support.zig");
const std = @import("std");

test {
    const R = struct {
        fn open() bool {
            return true;
        }
        fn close(_: ex.Queue, _: bool) void {}
    };
    var report: ex.Report = .{};
    try z.app(.{ z.resource(R.open, R.close), ex.worker, ex.runtime }).run(.{ &report, std.testing.io });
}
