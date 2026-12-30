const z = @import("zrx");
const ex = @import("support.zig");

test {
    const child = z.app(.{ z.value(ex.Config{ .name = "read only" }), ex.Read(*ex.Config) });
    var outer: ex.Config = .{ .name = "outer" };
    try z.app(.{ z.input(*ex.Config), child }).run(.{&outer});
}
