//! Static layout of the original program.
const z = @import("../root.zig");
const tree = @import("perf/tree.zig");

pub const Stage = tree.Stage;
pub const Layout = tree.Layout;

/// Specialize without running handlers or acquiring resources.
pub inline fn layout(app: anytype, comptime Bindings: type) Layout {
    @setEvalBranchQuota(z.di.quota);
    return comptime tree.describe(@TypeOf(app), z.meta.specialize(@TypeOf(app), Bindings));
}
