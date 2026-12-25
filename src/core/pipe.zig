//! A pipe describes a program at comptime. Each run owns its mutable state.
const std = @import("std");
const DI = @import("di.zig").DI;
const sources = @import("source.zig");
const assert = @import("assert.zig");
const transforms = @import("pipe/transform.zig");
const flattening = @import("pipe/flatten.zig");
const sequences = @import("pipe/sequence.zig");
const forks = @import("pipe/fork_join.zig");
const branches = @import("pipe/branch.zig");
const routes = @import("pipe/route.zig");
const workers = @import("pipe/worker.zig");
const runtime = @import("workers.zig");

pub const Emit = transforms.Emit;
pub const transform = transforms.transform;
pub const flatten = flattening.flatten;
pub const pipe = sequences.pipe;
pub const branch = branches.branch;
pub const Case = routes.Case;
pub const when = routes.when;
pub const otherwise = routes.otherwise;
pub const route = routes.route;
pub const worker = workers.worker;
pub const concurrent = workers.concurrent;

pub const Flow = enum { more, done };

/// No downstream receiver. A sink still flushes.
pub const End = struct {};

pub const Pipe = union(enum) {
    transform: type,
    flatten,
    pipe: []const Pipe,
    fork_join: forks.Spec,

    /// Initialize an open instance with .init(&di). Pass a downstream receiver
    /// to each push and close once with the last Flow, or .more for no input.
    /// Use run for pipes with workers so their storage is pinned before startup.
    pub fn Instance(comptime self: Pipe, In: type) type {
        return switch (self) {
            .transform => |H| transforms.Transform(In, H),
            .flatten => flattening.Flatten(In),
            .pipe => |children| sequences.Sequence(In, children),
            .fork_join => |spec| forks.ForkJoin(In, spec),
        };
    }

    /// Drive a terminated pipe manually, then close it before releasing DI.
    pub fn asRoot(comptime self: Pipe, In: type, di: anytype) Root(In, self.Instance(In), End) {
        return self.asRootWithReceiver(In, di, End{});
    }

    /// Drive an open synchronous pipe into a receiver with push(item) Flow.
    /// Stop on .done and close once. The caller retains the receiver and DI.
    pub fn asRootWithReceiver(
        comptime self: Pipe,
        In: type,
        di: anytype,
        receiver: anytype,
    ) Root(In, self.Instance(In), @TypeOf(receiver)) {
        comptime assert.manual(self.Instance(In));

        return .init(di, receiver);
    }

    /// Acquire dependencies, start all workers, drive the source and join
    /// before release. Only a pipe with workers needs std.Io from the run.
    pub fn run(comptime self: Pipe, input: anytype, deps: anytype) !void {
        const Source = @TypeOf(input);
        comptime assert.source(Source);

        var di: DI(@TypeOf(deps)) = .init(deps);
        try di.acquire();
        defer di.release();

        const Stage = self.Instance(Source.Item);
        var root: Root(Source.Item, Stage, End) = .init(&di, .{});
        const count = comptime runtime.tasks(Stage);
        if (count != 0) return runtime.run(&root, input, &di, count);

        sources.run(input, &di, &root);
        root.close();
    }
};

// A top-level root owns its instance. Nested roots borrow instances already
// initialized by the fork, and bind the receiver once its address is stable.
pub fn Root(In: type, Instance: type, Receiver: type) type {
    return struct {
        instance: Instance,
        receiver: Receiver,
        // Only an emitting pipe needs the last answer to decide whether to flush.
        flow: if (Receiver == End) void else Flow = if (Receiver == End) {} else .more,

        fn init(di: anytype, receiver: Receiver) @This() {
            comptime if (Receiver == End) assert.terminated(Instance.Output);

            return .{ .instance = .init(di), .receiver = receiver };
        }

        pub fn start(self: *@This(), input: *runtime.Demand) std.Io.ConcurrentError!void {
            try self.instance.start(input, self.receiver);
        }

        pub fn push(self: *@This(), item: In) Flow {
            if (Receiver == End) return self.instance.push(item, self.receiver);
            if (self.flow == .done) return .done;
            self.flow = self.instance.push(item, self.receiver);
            return self.flow;
        }

        pub fn close(self: *@This()) void {
            self.instance.close(if (Receiver == End) .done else self.flow, self.receiver);
        }
    };
}
