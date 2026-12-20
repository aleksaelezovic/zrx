//! The two pipes that run elsewhere. Both put incoming items in one
//! bounded buffer, and a full buffer makes the producer wait. `queue` has
//! one consumer, which owns everything after the buffer. `concurrent` has
//! several, each with a pipe of its own, taking turns at one output.
const std = @import("std");
const Io = std.Io;
const core = @import("pipe.zig");
const di = @import("di.zig");
const scope = @import("scope.zig");
const Input = @import("join.zig").Input;
const Flow = core.Flow;
const Meta = core.Meta;

/// `capacity` items wait for one task that runs `ops`.
pub fn queue(comptime capacity: usize, ops: anytype) core.Pipe(@TypeOf(ops), buffered, .{ .queue, capacity }) {
    return .{ .settings = ops };
}

/// `workers` tasks run `ops`, each with state of its own, and as many
/// items wait for them.
pub fn concurrent(comptime workers: usize, ops: anytype) core.Pipe(@TypeOf(ops), buffered, .{ .concurrent, workers }) {
    return .{ .settings = ops };
}

fn buffered(In: type, P: type, comptime spec: struct { enum { queue, concurrent }, usize }) Meta {
    const mode, const n = spec;
    const name = @tagName(mode);
    if (n == 0) @compileError(name ++ " expects a count of at least 1");
    if (@sizeOf(In) == 0) @compileError(name ++ " buffers its items, and a " ++ @typeName(In) ++ " has no size");
    const count = if (mode == .concurrent) n else 1;
    const child = Meta.of(P, In);
    const Child = child.State;
    const Join = Input(count, true);
    // Workers whose pipes start tasks each need a demand of their own.
    const nested = count > 1 and child.spawns;
    const State = struct {
        const Self = @This();
        io: Io,
        slots: [n]In,
        input: Io.Queue(In),
        children: [count]Child,
        demand: *scope.Demand,
        join: Join,
        fork: if (nested) scope.Fork(count) else void,
        /// The workers that still take items.
        wanting: if (count > 1) std.atomic.Value(usize) else void,

        pub fn init(self: *Self, settings: P, env: anytype) void {
            self.io = di.get(env, Io);
            self.input = .init(&self.slots);
            self.join = .{};
            if (count > 1) self.wanting = .init(count);
            for (&self.children) |*state| core.initState(state, settings, env);
        }

        pub fn push(self: *Self, item: In, _: anytype) !Flow {
            self.input.putOne(self.io, item) catch |err| switch (err) {
                error.Closed => return .done,
                error.Canceled => return error.Canceled,
            };
            return .more;
        }

        // The end travels with the items: the workers pass it on once
        // they have taken what is buffered.
        pub fn finish(self: *Self, _: anytype) !void {
            self.input.close(self.io);
        }

        pub fn stopInput(self: *Self) void {
            self.input.close(self.io);
            self.demand.withdraw(self.io);
        }

        pub fn Tasks(Down: type) type {
            const Out = Join.Port(Self, Down);
            const each = di.types(core.taskTypes(child, Out)) ++ .{Worker(Out)};
            var list: []const type = &.{};
            for (0..count) |_| list = list ++ each;
            return @Tuple(list);
        }

        pub fn tasks(self: *Self, down: anytype, demand: *scope.Demand) Tasks(@TypeOf(down)) {
            self.demand = demand;
            if (nested) self.fork.init(demand);
            const out = Join.connect(self, down);
            var all: Tasks(@TypeOf(down)) = undefined;
            comptime var at = 0;
            inline for (&self.children, 0..) |*state, i| {
                const need = if (nested) &self.fork.paths[i] else demand;
                inline for (core.tasksOf(child, state, out, need)) |task| {
                    all[at] = task;
                    at += 1;
                }
                all[at] = .{ .owner = self, .state = state, .down = out, .need = if (nested) need else {} };
                at += 1;
            }
            return all;
        }

        fn Worker(Down: type) type {
            return struct {
                owner: *Self,
                state: *Child,
                down: Down,
                need: if (nested) *scope.Demand else void,

                /// The run has failed: nobody waits on the buffer again.
                pub fn abort(worker: @This()) void {
                    worker.owner.join.close();
                    worker.owner.input.close(worker.owner.io);
                }

                pub fn run(worker: @This(), supervisor: *scope.Scope) !void {
                    const owner = worker.owner;
                    while (!owner.join.stopped()) {
                        const item = owner.input.getOne(owner.io) catch |err| switch (err) {
                            error.Closed => break,
                            error.Canceled => return error.Canceled,
                        };
                        if (owner.join.stopped()) break;
                        if (try worker.state.push(item, worker.down) == .done) {
                            if (nested) worker.need.withdraw(owner.io);
                            if (count == 1 or owner.wanting.fetchSub(1, .acq_rel) == 1) owner.stopInput();
                            break;
                        }
                    }
                    if (!supervisor.active()) return;
                    try core.finishState(worker.state, worker.down);
                }
            };
        }
    };
    return .{ .name = name, .Output = child.Output, .State = State, .spawns = true };
}
