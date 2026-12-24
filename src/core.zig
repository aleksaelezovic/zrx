//! The four ways to build a pipe, plus the types used by operators.
const composition = @import("core/pipe.zig");
const linear = @import("core/transform.zig");

pub const pipe = composition.pipe;
pub const transform = linear.transform;
pub const fork = @import("core/fork.zig").fork;
pub const worker = @import("core/worker.zig").worker;

pub const Pipe = composition.Pipe;
pub const Step = composition.Step;
pub const normalize = composition.normalize;
pub const Emit = linear.Emit;
pub const Many = linear.Many;

pub const check = @import("core/check.zig");
pub const di = @import("core/di.zig");
pub const source = @import("core/source.zig");
