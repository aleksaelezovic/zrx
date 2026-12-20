//! const total = z.pipe(.{ z.filter(even), z.fold(@as(u32, 0), add), z.forEach(store) });
//! try total.run(z.fromSlice(items), .{&result});
//!
//! Every operator is a pipe, and a tuple of pipes is a pipe. A pipe that
//! ends in a sink runs with a source and dependencies keyed by type. Each
//! run starts fresh, also when the same pipe appears in it twice.
//!
//! pipe(ops) runs where it is pushed to. queue(n, ops) buffers n items for
//! one task. concurrent(n, ops) has n tasks with state of their own and one
//! output. Buffered items must stay valid until they are consumed.
//!
//! branch gives an item to every path, route to the first case that
//! matches. A path that ends in a sink consumes its items. The others meet
//! at the next pipe, in the order they emit.
//!
//! A push answers !Flow, and its sender stops at .done. Whoever feeds a
//! pipe finishes it once: when it answers .done or when the input ends.
//! An input several producers share is finished by the last of them.
const core = @import("pipe.zig");
const ops = @import("ops.zig");
const split = @import("split.zig");
const work = @import("work.zig");
const source = @import("source.zig");

pub const Flow = core.Flow;
pub const End = core.End;
pub const Pipe = core.Pipe;
pub const Meta = core.Meta;
pub const pipe = core.pipe;
pub const queue = work.queue;
pub const concurrent = work.concurrent;

pub const fromSlice = source.fromSlice;
pub const fromProducer = source.fromProducer;
pub const merge = source.merge;
pub const Stop = @import("scope.zig").Stop;

pub const Bound = @import("di.zig").Bound;
pub const map = ops.map;
pub const filter = ops.filter;
pub const tap = ops.tap;
pub const takeWhile = ops.takeWhile;
pub const take = ops.take;
pub const skip = ops.skip;
pub const scan = ops.scan;
pub const fold = ops.fold;
pub const flatten = ops.flatten;
pub const forEach = ops.forEach;
pub const drain = ops.drain;

pub const branch = split.branch;
pub const route = split.route;
pub const when = split.when;
pub const otherwise = split.otherwise;
