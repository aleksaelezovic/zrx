const z = @import("zrx");
const ex = @import("support.zig");

test {
    const mirror = struct {
        fn copy(old: ex.Config) ex.Config {
            return old;
        }
    }.copy;
    const child = z.app(.{ z.resource(mirror, null), ex.Read(ex.Config) });
    try z.app(.{ z.value(ex.Config{ .name = "outer" }), child }).run(.{});
}
