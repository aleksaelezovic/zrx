//! const total = z.pipe(.{ z.filter(even), z.fold(0, add), z.forEach(store) });
//! try total.run(z.fromSlice(items), .{&result});
//!
//! Every operator is a pipe. A tuple composes pipes in order. A pipe
//! ending in a sink can run with a source and dependencies keyed by type.
//! Each run starts fresh, including when the same pipe appears twice.
//!
//! pipe(ops) runs inline. queue(n, ops) buffers n items for one consumer.
//! concurrent(n, ops) has n workers with private state and one serialized
//! output. Buffered items must stay valid until consumed.
//!
//! branch broadcasts and route selects the first match. Sinks consume
//! their items. Other paths join at the next pipe in emission order.
//! Inline paths push directly. Independent producers serialize pushes.
//!
//! A push returns !Flow. A producer stops on .done. On success a shared
//! input finishes once, after all producers have sent their final items.
const core = @import("pipe.zig");
const ops = @import("step.zig");
const split = @import("split.zig");
const work = @import("work.zig");
const source = @import("source.zig");

pub const Flow = core.Flow;
pub const End = core.End;
pub const pipe = core.pipe;

pub const fromSlice = source.fromSlice;
pub const fromProducer = source.fromProducer;
pub const merge = source.merge;
pub const Stop = @import("scope.zig").Stop;

pub const Bound = @import("di.zig").Bound;
pub const Step = ops.Step;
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
pub const queue = work.queue;
pub const concurrent = work.concurrent;
