//! A Pipe is a compile-time definition. Only its execution state lives at runtime.
const std = @import("std");
const Io = std.Io;
const di = @import("di.zig");
const types = @import("utils.zig");

pub const Flow = enum { more, done };
pub const End = opaque {};

/// The outer optional controls emission, even when T itself is optional.
pub fn Step(T: type) type {
    return struct {
        pub const Output = if (T == void) End else T;
        item: ?T = null,
        flow: Flow = .more,
    };
}

pub const Pipe = struct {
    implementation: type,
    metadata: Metadata = .{},

    /// Each occurrence starts with its own mutable copy of initial.
    pub fn step(comptime initial: anytype, comptime f: anytype) Pipe {
        const State = @TypeOf(initial);
        return .custom(struct {
            state: State = initial,
            stopped: bool = false,

            pub fn Output(In: type) type {
                return types.stepOutput(f, State, In);
            }

            pub fn push(self: *@This(), item: anytype, ctx: anytype) !Flow {
                if (self.stopped) return .done;
                const result = f(&self.state, item, ctx);
                self.stopped = result.flow == .done;
                if (@TypeOf(result).Output != End) {
                    if (result.item) |value| if (try ctx.push(value) == .done) return .done;
                }
                return result.flow;
            }
        });
    }

    /// A custom state supplies push and optionally init and finish.
    pub fn custom(Implementation: type) Pipe {
        return .{ .implementation = Implementation };
    }

    pub fn withMetadata(comptime self: Pipe, comptime key: []const u8, comptime value: anytype) Pipe {
        return .{ .implementation = self.implementation, .metadata = self.metadata.put(key, value) };
    }

    pub fn run(comptime self: Pipe, src: anytype, deps: anytype) !void {
        @setEvalBranchQuota(100_000);
        const Target = types.Target(self, @TypeOf(src), @TypeOf(deps));
        var event: Io.Event = .unset;
        const signal = Stop{ .event = &event };
        const env = deps ++ .{signal};
        comptime di.assertDependencies(@TypeOf(env));

        const Context = Run(@TypeOf(src), Target, @TypeOf(env));
        var ctx = Context{ .source = &src, .deps = &env };
        if (comptime types.threaded(Target)) return runTasks(ctx.get(Io), signal, Context.launch, .{&ctx});

        const end: *const Context = &ctx;
        try create(&ctx.state, {}, end);
        try src.run(&ctx);
        try finishChild(&ctx.state, end);
    }
};

/// The source pushes through the mutable context. A read-only pointer to
/// the same run gives sinks DI and stop control without a path back upstream.
fn Run(Source: type, Target: type, Env: type) type {
    return struct {
        const Self = @This();
        const check_stop = types.threaded(Target) or types.threaded(Source);

        source: *const Source,
        state: Target = undefined,
        deps: *const Env,

        pub const get = di.get;
        pub const call = di.call;

        pub fn push(ctx: *Self, item: Source.Item) !Flow {
            if (check_stop and ctx.get(Stop).requested()) return .done;
            return ctx.state.push(item, @as(*const Self, ctx));
        }

        pub fn stop(ctx: *const Self, io: Io) void {
            ctx.get(Stop).stop(io);
        }

        fn launch(tasks: anytype, ctx: *Self) !void {
            try create(&ctx.state, tasks, @as(*const Self, ctx));
            try tasks.spawn(produce, .{ ctx, &tasks.aborted });
        }

        fn produce(ctx: *Self, aborted: *Io.Event) !void {
            try ctx.source.run(ctx);
            if (!aborted.isSet()) try finishChild(&ctx.state, @as(*const Self, ctx));
        }
    };
}

/// Queues and their workers need stable addresses throughout the run.
pub fn create(target: anytype, tasks: anytype, ctx: anytype) !void {
    const S = @TypeOf(target.*);
    if (@hasDecl(S, "initInPlace")) return target.initInPlace(tasks, ctx);
    target.* = if (@hasDecl(S, "init")) S.init(ctx) else .{};
}

pub fn finishChild(target: anytype, ctx: anytype) !void {
    if (@hasDecl(@TypeOf(target.*), "finish")) try target.finish(ctx);
}

pub fn pipe(comptime ops: anytype) Pipe {
    const op: Pipe = .custom(struct {
        pub fn For(In: type) type {
            const layout = types.chain(In, ops);
            return struct {
                pub const Output = layout.Output;
                pub const threaded = types.threaded(layout.Tuple);
                children: layout.Tuple,

                pub fn initInPlace(self: *@This(), tasks: anytype, ctx: anytype) !void {
                    inline for (&self.children, 0..) |*child, i|
                        try create(child, tasks, next(&self.children, i + 1, ctx));
                }

                pub fn push(self: *@This(), item: In, ctx: anytype) !Flow {
                    return next(&self.children, 0, ctx).push(item);
                }

                pub fn finish(self: *@This(), ctx: anytype) !void {
                    inline for (&self.children, 0..) |*child, i|
                        try finishChild(child, next(&self.children, i + 1, ctx));
                }
            };
        }
    });

    return op.withMetadata("name", "pipe");
}

// The remaining children form the context for the current operator.
fn next(children: anytype, comptime i: usize, parent: anytype) if (i == children.len) @TypeOf(parent) else struct {
    ops: @TypeOf(children),
    tail: @TypeOf(parent),

    pub const call = di.call;

    pub fn get(ctx: @This(), T: type) T {
        return ctx.tail.get(T);
    }

    pub fn stop(ctx: @This(), io: Io) void {
        ctx.tail.stop(io);
    }

    pub fn push(ctx: @This(), item: anytype) !Flow {
        return ctx.ops[i].push(item, next(ctx.ops, i + 1, ctx.tail));
    }
} {
    if (i == children.len) return parent;
    return .{ .ops = children, .tail = parent };
}

// Typed compile-time entries. Replacing a key can also change its value type.
const Metadata = struct {
    const Entry = struct { key: []const u8, Value: type };
    entries: []const Entry = &.{},

    fn put(comptime self: Metadata, comptime key: []const u8, comptime value: anytype) Metadata {
        @setEvalBranchQuota(100_000);
        const item: Entry = .{ .key = key, .Value = struct {
            const data = value;
        } };
        for (self.entries, 0..) |entry, i| {
            if (std.mem.eql(u8, entry.key, key))
                return .{ .entries = self.entries[0..i] ++ .{item} ++ self.entries[i + 1 ..] };
        }
        return .{ .entries = self.entries ++ .{item} };
    }

    fn lookup(comptime self: Metadata, comptime key: []const u8) type {
        for (self.entries) |entry| if (std.mem.eql(u8, entry.key, key)) return entry.Value;
        return struct {
            const data = null;
        };
    }

    pub fn get(comptime self: Metadata, comptime key: []const u8) @TypeOf(self.lookup(key).data) {
        return self.lookup(key).data;
    }
};

/// A producer may wait on this signal between pushes.
pub const Stop = struct {
    event: *Io.Event,

    pub fn requested(self: Stop) bool {
        return self.event.isSet();
    }

    pub fn wait(self: Stop, io: Io) Io.Cancelable!void {
        return self.event.wait(io);
    }

    pub fn stop(self: Stop, io: Io) void {
        self.event.set(io);
    }
};

/// Workers and merged sources report their results through std.Io.Select.
/// The first error cancels and joins the group before any pipe state goes away.
pub fn runTasks(io: Io, stop: Stop, comptime launch: anytype, args: anytype) !void {
    const E = types.TaskErrors(launch, @TypeOf(args));
    const Result = union(enum) { result: E!void };
    const Tasks = struct {
        jobs: Io.Select(Result),
        count: usize = 0,
        aborted: Io.Event = .unset,

        pub fn spawn(self: *@This(), comptime f: anytype, params: anytype) !void {
            const Task = struct {
                fn call(values: @TypeOf(params)) E!void {
                    try @call(.auto, f, values);
                }
            };
            try self.jobs.concurrent(.result, Task.call, .{params});
            self.count += 1;
        }
    };
    var tasks = Tasks{ .jobs = .init(io, &.{}) };
    defer tasks.jobs.cancelDiscard();
    errdefer {
        tasks.aborted.set(io);
        stop.stop(io);
    }
    // A running child may trigger cancellation while its siblings are
    // still being started. Keep the request pending until the first await.
    {
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        try @call(.auto, launch, .{&tasks} ++ args);
    }
    for (0..tasks.count) |_| try (try tasks.jobs.await()).result;
    try io.checkCancel();
}

/// Several children can push into one destination. They share its stop
/// answer. A single child stopping ends only that child's input.
pub fn Join(comptime n: usize, comptime threaded: bool) type {
    const shared = threaded and n > 1;
    return struct {
        const Self = @This();
        io: if (threaded) Io else void,
        mutex: if (shared) Io.Mutex else void = if (shared) .init else {},
        closed: if (shared) std.atomic.Value(bool) else bool = if (shared) .init(false) else false,
        active: if (shared) std.atomic.Value(usize) else void = if (shared) .init(n) else {},
        ended: if (shared) [n]std.atomic.Value(bool) else void = if (shared) @splat(.init(false)) else {},

        pub fn init(ctx: anytype) Self {
            return .{ .io = if (threaded) ctx.get(Io) else {} };
        }

        pub fn stopped(self: *Self) bool {
            return if (shared) self.closed.load(.acquire) else self.closed;
        }

        pub fn to(self: *Self, i: usize, parent: anytype) Output(@TypeOf(parent)) {
            if (n == 1) return parent;
            return .{ .join = self, .i = i, .tail = parent };
        }

        fn Output(Down: type) type {
            if (n == 1) return Down;
            return struct {
                join: *Self,
                i: usize,
                tail: Down,

                pub fn push(out: @This(), item: anytype) !Flow {
                    const j = out.join;
                    if (shared) try j.mutex.lock(j.io);
                    defer if (shared) j.mutex.unlock(j.io);
                    if (j.stopped()) return .done;
                    errdefer if (shared) j.closed.store(true, .release);
                    const flow = try out.tail.push(item);
                    if (flow == .done) {
                        if (shared) {
                            j.closed.store(true, .release);
                            out.tail.stop(j.io);
                        } else j.closed = true;
                    }
                    return flow;
                }

                pub const call = di.call;

                pub fn get(out: @This(), T: type) T {
                    return out.tail.get(T);
                }

                pub fn stop(out: @This(), io: Io) void {
                    const j = out.join;
                    if (shared) {
                        if (j.ended[out.i].swap(true, .acq_rel)) return;
                        if (j.active.fetchSub(1, .acq_rel) != 1) return;
                    }
                    out.tail.stop(io);
                }
            };
        }
    };
}
