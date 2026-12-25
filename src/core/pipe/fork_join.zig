const std = @import("std");
const pipes = @import("../pipe.zig");
const runtime = @import("../workers.zig");
const Join = @import("join.zig").Join;
const Receiver = @import("join.zig").Receiver;
const Continuation = @import("sequence.zig").Continuation;
const workers = @import("worker.zig");
const utils = @import("../utils.zig");
const Atomic = std.atomic.Value;
const Flow = pipes.Flow;

/// Each path has its own instance. The source decides how an input gets
/// there. Only a queued source starts a reader task for each child.
pub const Spec = struct {
    children: []const pipes.Pipe,
    source: type,
};

pub fn forkJoin(comptime children: []const pipes.Pipe, Source: type) pipes.Pipe {
    return .{ .fork_join = .{ .children = children, .source = Source } };
}

pub fn ForkJoin(In: type, comptime spec: Spec) type {
    @setEvalBranchQuota(100_000);

    const Source = spec.source.Instance(In);
    if (spec.source.starts_workers) return workers.Consumers(In, Source, spec.children);
    return Paths(In, Source, spec.children, void);
}

fn Paths(In: type, Source: type, comptime paths: []const pipes.Pipe, Tail: type) type {
    const count = paths.len;
    var stages: [count]type = undefined;
    var jobs: usize = 0;
    var emitters: usize = 0;
    for (paths, 0..) |path, i| {
        stages[i] = path.Instance(In);
        jobs += runtime.tasks(stages[i]);
        if (emitsAsync(stages[i])) emitters += 1;
    }
    const Stages = @Tuple(&stages);
    const types = @typeInfo(Stages).@"struct".field_types;
    const Out = Source.Output(types);
    const child_tasks = jobs;
    const parallel = child_tasks != 0;
    const joined = parallel and Out != null;
    const writers = emitters;

    return struct {
        const Self = @This();
        pub const Output = if (Tail == void) Out else Tail.Output;
        pub const tasks = child_tasks + runtime.tasks(Tail);

        pub fn Then(comptime rest: []const pipes.Pipe) type {
            const Next = Continuation(Out, Tail, rest);
            return Paths(In, Source, paths, Next);
        }

        source: Source,
        children: Stages,
        inputs: [count]Flow = @splat(.more),
        // Direct paths share one writer. Each asynchronous path closes its own port.
        output: Join(if (joined) writers + 1 else 0, Tail),
        producers: if (writers == 0) void else [writers]*runtime.Demand = undefined,
        demands: if (parallel) [count]runtime.Demand else void = undefined,
        active: if (parallel) Atomic(usize) else void = if (parallel) .init(count) else {},

        pub fn init(di: anytype) Self {
            return .{
                .source = .init(di),
                .children = utils.initChildren(Stages, di),
                .output = .init(di),
            };
        }

        pub fn start(self: *Self, input: *runtime.Demand, down: anytype) std.Io.ConcurrentError!void {
            if (joined) {
                self.output.demand = .{
                    .scope = input.scope,
                    .upstream = input,
                    .target = .{ .join = &.{} },
                };
                try self.output.start(down);
            }
            inline for (&self.demands, 0..) |*demand, i| {
                demand.* = .{
                    .scope = input.scope,
                    .upstream = input,
                    .target = .{ .path = &self.active },
                    // An emitting path is already wired into the shared stop.
                    .independent = input.independent or types[i].Output == null,
                };
                if (comptime runtime.tasks(types[i]) != 0) {
                    var root = self.rootAt(i, down);
                    try root.start(demand);
                }
            }
            if (joined) std.debug.assert(self.output.demand.target.join.len == writers);
        }

        pub fn retired(self: *const Self) bool {
            if (parallel) return self.closed() or self.active.load(.acquire) == 0;
            return self.output.state != .open;
        }

        pub fn push(self: *Self, item: In, down: anytype) Flow {
            if (self.retired()) return .done;

            const receivers = Receivers(@TypeOf(down)){ .owner = self, .down = down };
            const flow = self.source.push(item, receivers);
            if (!parallel and flow == .done and !self.closed()) self.output.state = .draining;
            return flow;
        }

        fn closed(self: *const Self) bool {
            return self.output.closed();
        }

        fn Receivers(Down: type) type {
            return struct {
                pub const len = count;

                owner: *Self,
                down: Down,

                pub fn send(out: @This(), comptime i: usize, item: In) Flow {
                    const self = out.owner;
                    if (self.inputs[i] == .done or (parallel and self.demands[i].done())) return .done;
                    var child = self.rootAt(i, out.down);
                    self.inputs[i] = child.push(item);
                    if (parallel and self.inputs[i] == .done) self.demands[i].stop();
                    return self.inputs[i];
                }

                pub fn closed(out: @This()) bool {
                    return out.owner.closed();
                }

                pub fn remaining(out: @This()) Flow {
                    const self = out.owner;
                    if (parallel) return if (self.retired()) .done else .more;
                    if (self.closed()) return .done;
                    for (self.inputs) |input| if (input == .more) return .more;
                    return .done;
                }
            };
        }

        fn rootAt(self: *Self, comptime i: usize, down: anytype) pipes.Root(In, *types[i], Port(i, @TypeOf(down))) {
            return .{
                .instance = &self.children[i],
                .receiver = if (types[i].Output == null) .{} else .{ .owner = self, .down = down },
                .flow = if (types[i].Output == null) {} else self.inputs[i],
            };
        }

        pub fn close(self: *Self, _: Flow, down: anytype) void {
            inline for (&self.children, 0..) |*child, i| {
                // Sinks still flush after the shared output stops.
                if (parallel) self.demands[i].flushing = true;
                // An asynchronous path still has to return its writer to the join.
                const direct = comptime !emitsAsync(types[i]);
                if (direct and (@TypeOf(down) == pipes.End or self.closed()))
                    child.close(.done, pipes.End{})
                else {
                    var root = self.rootAt(i, down);
                    root.close();
                }
            }
            if (joined) self.output.leave(down);
        }

        fn Port(comptime i: usize, Down: type) type {
            if (types[i].Output == null) return pipes.End;
            if (@hasDecl(Source, "names") and Source.names.len != 0)
                return Receiver(Self, Down, .{ .Union = Out.?, .name = Source.names[i] });
            return Receiver(Self, Down, null);
        }
    };
}

fn emitsAsync(Stage: type) bool {
    return runtime.tasks(Stage) != 0 and Stage.Output != null;
}

pub fn commonOutput(comptime types: []const type, comptime check: anytype) ?type {
    var output: ?type = null;
    for (types) |Stage| {
        const T = Stage.Output orelse continue;
        if (output) |U| check(U, T);
        output = T;
    }
    return output;
}
