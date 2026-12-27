//! General-purpose stream operators.
const item = @import("ops/item.zig");
const prefix = @import("ops/prefix.zig");
const accumulate = @import("ops/accumulate.zig");

pub const map = item.map;
pub const filter = item.filter;
pub const tap = item.tap;
pub const take = prefix.take;
pub const skip = prefix.skip;
pub const takeWhile = prefix.takeWhile;
pub const fold = accumulate.fold;
pub const scan = accumulate.scan;
pub const flatten = @import("core/pipe.zig").flatten;
pub const forEach = @import("ops/sink.zig").forEach;
