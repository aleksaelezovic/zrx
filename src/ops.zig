//! General-purpose stream operators.
const item = @import("ops/item.zig");
const prefix = @import("ops/prefix.zig");
const accumulate = @import("ops/accumulate.zig");
const buffer = @import("ops/buffer.zig");
const sink = @import("ops/sink.zig");

pub const map = item.map;
pub const filter = item.filter;
pub const filterMap = item.filterMap;
pub const tap = item.tap;
pub const take = prefix.take;
pub const skip = prefix.skip;
pub const takeWhile = prefix.takeWhile;
pub const skipWhile = prefix.skipWhile;
pub const fold = accumulate.fold;
pub const scan = accumulate.scan;
pub const Batch = buffer.Batch;
pub const batch = buffer.batch;
pub const flatten = item.flatten;
pub const flatMap = item.flatMap;
pub const forEach = sink.forEach;
pub const drain = sink.drain;
