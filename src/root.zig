//! Compose stream types and run them against a source with z.run(app, source).
//! For manual input, keep the owner in place until the handle closes.
//!
//!     var owner = app.init(.empty);
//!     var handle = try owner.open();
//!     defer handle.close();
//!     for (items) |item| if (handle.push(item) == .done) break;
//!
//! provide(bindings, child) opens once per run. using(bindings, child)
//! opens per item. Batch storage is explicit, for example batch(u16, 3).
pub const core = @import("core.zig");
pub const ops = @import("ops.zig");
pub const ext = @import("ext.zig");

pub const run = core.run;
pub const Flow = core.Flow;
pub const Pipe = core.Pipe;
pub const Stream = core.Stream;
pub const Deps = core.Deps;
pub const pipe = core.pipe;

pub const Bound = core.Bound;
pub const resource = core.resource;
pub const value = core.value;
pub const provide = core.provide;
pub const using = core.using;

pub const fromValue = core.fromValue;
pub const fromSlice = core.fromSlice;
pub const range = core.range;
pub const fromIterator = core.fromIterator;
pub const concat = core.concat;

pub const map = ops.map;
pub const filter = ops.filter;
pub const filterMap = ops.filterMap;
pub const tap = ops.tap;
pub const take = ops.take;
pub const skip = ops.skip;
pub const takeWhile = ops.takeWhile;
pub const skipWhile = ops.skipWhile;
pub const fold = ops.fold;
pub const scan = ops.scan;
pub const Batch = ops.Batch;
pub const batch = ops.batch;
pub const flatten = ops.flatten;
pub const flatMap = ops.flatMap;
pub const forEach = ops.forEach;
pub const drain = ops.drain;

pub const File = ext.io.File;
pub const file = ext.io.file;
pub const stdin = ext.io.stdin;
pub const Reader = ext.io.Reader;
pub const reader = ext.io.reader;
pub const Line = ext.io.Line;
pub const lines = ext.io.lines;
pub const lineViews = ext.io.lineViews;
