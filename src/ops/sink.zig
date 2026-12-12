//! Terminal operators: where a pipe ends.
const Apply = @import("transform.zig").Apply;

/// Ends the pipe by running `handler(deps..., item)` for every item.
pub fn forEach(comptime handler: anytype) Apply(.forEach, handler) {
    return .{};
}

/// Ends the pipe by discarding every item.
pub fn drain() Apply(.drain, discard) {
    return .{};
}

fn discard(_: anytype) void {}
