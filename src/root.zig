//! Pipe definitions are values. Each occurrence gets fresh state at run.
//! program(source, pipe).run(deps) binds dependencies by type. Only a pipe
//! ending in End can run. Any pipe argument can be an operator tuple.
//!
//! pipe(ops) runs inline. queue(n, ops) buffers n items for one consumer.
//! concurrent(n, ops) has n workers with private state and one serialized
//! output. Buffered items must stay valid until consumed.
//!
//! A push returns !Flow. A producer stops on .done. On success each pipe
//! finishes in order, including any final pushes. Join owners finish their
//! shared output once.
const core = @import("pipe.zig");
const ops = @import("step.zig");
const split = @import("split.zig");
const work = @import("work.zig");
const source = @import("source.zig");

pub const Execution = core.Execution;
pub const Flow = core.Flow;
pub const End = core.End;
pub const pipe = core.pipe;
pub const program = core.program;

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
