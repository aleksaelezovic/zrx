//! Test-only access to open pipes, their scopes and the source driver.
pub const zrx = @import("ops.zig");
const pipes = @import("core/pipe.zig");
pub const Root = @import("core/di.zig").Root;
pub const End = pipes.End;
pub const run = pipes.run;
pub var empty: Root(.{ .sequence = &.{} }) = .{};

pub fn Instance(comptime op: zrx.Operator, In: type, Scope: type, Downstream: type) type {
    return pipes.InstanceOf(op, In, if (Scope == void) @TypeOf(empty) else Scope, Downstream, null);
}
