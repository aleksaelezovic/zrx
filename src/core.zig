//! Public pipe contracts, composition, dependency bindings and sources.
const pipes = @import("core/pipe.zig");
const di = @import("core/di.zig");
const source = @import("core/source.zig");

pub const run = pipes.run;
pub const Flow = pipes.Flow;
pub const Operator = pipes.Operator;
pub const Emit = pipes.Emit;
pub const transform = pipes.transform;
pub const pipe = pipes.sequence;

/// Compile-time checks for custom operators.
pub const assert = struct {
    /// Require an explicitly fallible parameter for error items.
    /// Pass the input type and the corresponding Bound.inputs entry.
    pub const handled = @import("core/assert.zig").handled;
};

pub const Bound = di.Bound;
pub const resource = di.resource;
pub const value = di.value;
pub const provide = pipes.provide;
pub const using = pipes.using;

pub const fromValue = source.fromValue;
pub const fromSlice = source.fromSlice;
pub const range = source.range;
pub const fromIterator = source.fromIterator;
pub const concat = source.concat;
