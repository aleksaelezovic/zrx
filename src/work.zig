//! Both execution strategies put incoming items in one bounded queue.
//! A single consumer owns the full continuation. Workers own private
//! pipes and share a serialized output.
const std = @import("std");
const Io = std.Io;
const core = @import("pipe.zig");
const di = @import("di.zig");
const runtime = @import("scope.zig");
const Flow = core.Flow;

pub fn queue(comptime capacity: usize, ops: anytype) Buffered(.queue, capacity, core.Of(@TypeOf(ops))) {
    return .{ .pipe = core.normalize(ops) };
}

pub fn concurrent(comptime workers: usize, ops: anytype) Buffered(.concurrent, workers, core.Of(@TypeOf(ops))) {
    return .{ .pipe = core.normalize(ops) };
}

fn Buffered(comptime mode: core.Execution, comptime n: usize, P: type) type {
    if (n == 0) @compileError(@tagName(mode) ++ " needs a positive count");
    const count = if (mode == .concurrent) n else 1;
    return struct {
        const Op = @This();
        pub const name = @tagName(mode);
        pub const execution = mode;
        pub const capacity = n;
        pub const workers = count;
        pipe: P,

        pub fn Stage(Env: type, In: type) type {
            const Child = P.Stage(Env, In);
            const Join = core.Connection(count, true);
            const nested = count > 1 and di.types(core.Jobs(Child, core.Closed)).len != 0;
            if (@sizeOf(In) == 0) @compileError("queued items must carry data");
            return struct {
                const Self = @This();
                pub const Input = In;
                pub const Output = Child.Output;
                pub const owns_tail = true;
                io: Io,
                slots: [n]In,
                input: Io.Queue(In),
                children: [count]Child,
                demand: *runtime.Demand,

                join: Join,
                fork: if (nested) runtime.Fork(count) else void,
                wanting: if (count > 1) std.atomic.Value(usize) else void,

                pub fn init(self: *Self, op: *const Op, env: Env) void {
                    self.io = di.get(env, Io);
                    self.input = .init(&self.slots);
                    self.join = .{};
                    if (count > 1) self.wanting = .init(count);
                    for (&self.children) |*child| core.initState(child, &op.pipe, env);
                }

                pub fn push(self: *Self, item: In, _: anytype) !Flow {
                    self.input.putOne(self.io, item) catch |err| switch (err) {
                        error.Closed => return .done,
                        error.Canceled => return error.Canceled,
                    };
                    return .more;
                }

                pub fn finish(self: *Self, _: anytype) !void {
                    self.input.close(self.io);
                }

                pub fn stopInput(self: *Self) void {
                    self.input.close(self.io);
                    self.demand.withdraw(self.io);
                }

                pub fn Tasks(Down: type) type {
                    const Out = Join.Port(Self, Down);
                    const jobs = di.types(core.Jobs(Child, Out)) ++ .{Worker(Out)};
                    var all: []const type = &.{};
                    for (0..count) |_| all = all ++ jobs;
                    return @Tuple(all);
                }

                pub fn tasks(self: *Self, down: anytype, demand: *runtime.Demand) Tasks(@TypeOf(down)) {
                    self.demand = demand;
                    if (nested) self.fork.init(demand);
                    const out = Join.connect(self, down);
                    var jobs: Tasks(@TypeOf(down)) = undefined;
                    comptime var at = 0;
                    inline for (&self.children, 0..) |*child, i| {
                        const need = if (nested) &self.fork.paths[i] else demand;
                        inline for (core.connect(child, out, need)) |job| {
                            jobs[at] = job;
                            at += 1;
                        }
                        jobs[at] = .{ .owner = self, .child = child, .down = out, .need = if (nested) need else {} };
                        at += 1;
                    }
                    return jobs;
                }

                fn Worker(Down: type) type {
                    return struct {
                        owner: *Self,
                        child: *Child,
                        down: Down,
                        need: if (nested) *runtime.Demand else void,

                        pub fn abort(worker: @This()) void {
                            worker.owner.join.close();
                            worker.owner.input.close(worker.owner.io);
                        }

                        pub fn run(worker: @This(), scope: *runtime.Scope) !void {
                            const owner = worker.owner;
                            while (!owner.join.stopped()) {
                                const item = owner.input.getOne(owner.io) catch |err| switch (err) {
                                    error.Closed => break,
                                    error.Canceled => return error.Canceled,
                                };
                                if (owner.join.stopped()) break;
                                if (try worker.child.push(item, worker.down) == .done) {
                                    if (nested) worker.need.withdraw(owner.io);
                                    if (count == 1 or owner.wanting.fetchSub(1, .acq_rel) == 1) owner.stopInput();
                                    break;
                                }
                            }
                            if (!scope.active()) return;
                            try core.finishState(worker.child, worker.down);
                        }
                    };
                }
            };
        }
    };
}
