//! General-purpose stream operators.
const stateless = @import("ops/stateless.zig");

pub const map = stateless.map;
pub const filter = stateless.filter;
pub const take = @import("ops/prefix.zig").take;
pub const fold = @import("ops/accumulate.zig").fold;
pub const flatten = @import("core/pipe.zig").flatten;
pub const forEach = @import("ops/sink.zig").forEach;
