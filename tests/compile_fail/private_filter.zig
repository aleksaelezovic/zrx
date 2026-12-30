const z = @import("zrx");
const ex = @import("support.zig");
const std = @import("std");
test {
    const F = struct {
        fn allowed(_: *const ex.Queue, _: u32) bool {
            return true;
        }
    };
    const api = z.pipe(.{ ex.source, z.filter(F.allowed), ex.sink });
    var report: ex.Report = .{};
    try z.app(.{ ex.runtime, ex.worker, api }).run(.{ std.testing.io, &report });
}
