//! Both execution strategies put incoming items in one bounded queue.
//! A single consumer owns the full continuation. Workers own private
//! synchronous pipes and share a serialized output.
const std = @import("std");
const Io = std.Io;
const core = @import("pipe.zig");
const di = @import("di.zig");
const runtime = @import("scope.zig");
const Join = @import("join.zig").Join;
const Flow = core.Flow;

pub fn queue(comptime capacity: usize, ops: anytype) Buffered(.queue, capacity, core.Of(@TypeOf(ops))) {
    return .{ .pipe = core.normalize(ops) };
}

pub fn concurrent(comptime workers: usize, ops: anytype) Buffered(.concurrent, workers, core.Of(@TypeOf(ops))) {
    return .{ .pipe = core.normalize(ops) };
}

fn Buffered(comptime mode: core.Execution, comptime n: usize, P: type) type {
    if (n == 0) @compileError(@tagName(mode) ++ " needs a positive count");
    const pool = mode == .concurrent;
    const count = if (pool) n else 1;
    return struct {
        const Op = @This();
        pub const name = @tagName(mode);
        pub const execution = mode;
        pub const capacity = n;
        pub const workers = count;
        pipe: P,

        pub fn Stage(Env: type, In: type) type {
            const Child = P.Stage(Env, In);
            if (pool and di.types(Child.Tasks(core.Closed)).len != 0)
                @compileError("worker pipes must be synchronous");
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

                // A worker can stop taking input and still owe final output.
                wanting: if (pool) std.atomic.Value(usize) else void,
                unfinished: if (pool) std.atomic.Value(usize) else void,
                stopped: std.atomic.Value(bool),
                output_mutex: if (pool) Io.Mutex else void,

                pub fn init(self: *Self, op: *const Op, env: Env) void {
                    self.io = di.get(env, Io);
                    self.input = .init(&self.slots);
                    self.stopped = .init(false);
                    if (pool) {
                        self.wanting = .init(count);
                        self.unfinished = .init(count);
                        self.output_mutex = .init;
                    }
                    for (&self.children) |*child| child.init(&op.pipe, env);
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

                fn stopInput(self: *Self) void {
                    self.input.close(self.io);
                    self.demand.withdraw(self.io);
                }

                pub fn outputStopped(self: *Self) bool {
                    return self.stopped.load(.acquire);
                }
                pub fn outputFailed(self: *Self) void {
                    self.stopped.store(true, .release);
                }
                pub fn outputDone(self: *Self) void {
                    self.stopped.store(true, .release);
                    self.stopInput();
                }

                pub fn Tasks(Down: type) type {
                    const active: [count]type = @splat(Worker(Down));
                    if (pool) return @Tuple(&active);
                    return @Tuple(&active ++ di.types(Child.Tasks(Down)));
                }

                pub fn tasks(self: *Self, down: anytype, demand: *runtime.Demand) Tasks(@TypeOf(down)) {
                    self.demand = demand;
                    var jobs: Tasks(@TypeOf(down)) = undefined;
                    inline for (0..count) |i| jobs[i] = .{ .owner = self, .child = &self.children[i], .down = down };
                    if (!pool) {
                        inline for (self.children[0].tasks(down, demand), 0..) |job, i| jobs[count + i] = job;
                    }
                    return jobs;
                }

                fn Worker(Down: type) type {
                    return struct {
                        owner: *Self,
                        child: *Child,
                        down: Down,

                        pub fn abort(worker: @This()) void {
                            worker.owner.outputFailed();
                            worker.owner.input.close(worker.owner.io);
                        }

                        pub fn run(worker: @This(), scope: *runtime.Scope) !void {
                            const owner = worker.owner;
                            const out = if (pool) Join(Self, Output, Down, .serialized){ .owner = owner, .down = worker.down } else worker.down;
                            while (!owner.outputStopped()) {
                                const item = owner.input.getOne(owner.io) catch |err| switch (err) {
                                    error.Closed => break,
                                    error.Canceled => return error.Canceled,
                                };
                                if (owner.outputStopped()) break;
                                if (try worker.child.push(item, out) == .done) {
                                    if (!pool or owner.wanting.fetchSub(1, .acq_rel) == 1) owner.stopInput();
                                    break;
                                }
                            }
                            if (!scope.active()) return;
                            try worker.child.finish(out);
                            if (pool and owner.unfinished.fetchSub(1, .acq_rel) == 1) try core.end(worker.down);
                        }
                    };
                }
            };
        }
    };
}
