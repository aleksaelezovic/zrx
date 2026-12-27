//! Use `z.core` for pipes, sources and bindings, `z.ops` for stream operators,
//! and `z.ext.io` for file and line input. Common names are also available
//! directly on `z`.
//!
//! Export `pub const main = z.main(app, source);`, call `try z.run(app, source)`
//! with runtime inputs, or push items manually.
//!
//!     var stream: app.Stream(Item) = .empty;
//!     var input = try stream.init();
//!     defer input.deinit();
//!     for (items) |item| if (input.push(item) == .done) break;
//!
//! Read a file with the same reader type regardless of buffer size.
//! The handler accepts `error{ ReadFailed, StreamTooLong }!z.Line(4096)`.
//!
//!     const Log = struct {};
//!     const app = z.provide(z.forEach(onLine), .{
//!         z.process.init, z.process.io,
//!         z.file(Log, "./access.log"), z.reader(z.File(Log), 8192),
//!     });
//!     pub const main = z.main(app, z.lines(z.Reader(Log), 4096));
pub const core = @import("core.zig");
pub const ops = @import("ops.zig");
pub const ext = @import("ext.zig");
pub const process = @import("process.zig");

pub const main = process.main;
pub const run = core.run;
pub const Flow = core.Flow;
pub const Operator = core.Operator;
pub const Emit = core.Emit;
pub const transform = core.transform;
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
pub const flatten = ops.flatten;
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
