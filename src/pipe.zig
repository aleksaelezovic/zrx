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
                if (result.item) |value| {
                    if (@TypeOf(value) != void and try ctx.push(value) == .done) return .done;
                }
                return result.flow;
            }
        });
    }

    /// A custom state supplies push and optionally init and finish.
    pub fn custom(Implementation: type) Pipe {
        @setEvalBranchQuota(100_000);
        return .{ .implementation = Implementation };
    }

    pub fn withMetadata(comptime self: Pipe, comptime key: []const u8, comptime value: anytype) Pipe {
        return .{ .implementation = self.implementation, .metadata = self.metadata.put(key, value) };
    }

    pub fn run(comptime self: Pipe, src: anytype, deps: anytype) !void {
        @setEvalBranchQuota(100_000);
        const Target = types.Target(self, @TypeOf(src), @TypeOf(deps));
        var event: Io.Event = .unset;
        const env = deps ++ .{Stop{ .event = &event }};
        comptime di.assertDependencies(@TypeOf(env));

        const Runner = Run(@TypeOf(src), Target, @TypeOf(env));
        var ctx = Runner{ .deps = env };
        if (comptime types.threaded(Target)) return runTasks(&ctx, Runner.launch, .{&src});

        const end: *const Runner = &ctx;
        try initState(&ctx.state, {}, end);
        try src.run(&ctx);
        try finishState(&ctx.state, end);
    }
};

/// The source pushes through the mutable context. A read-only pointer to
/// the same run gives sinks DI and stop control without a path back upstream.
fn Run(Source: type, Target: type, Env: type) type {
    return struct {
        const Self = @This();
        const check_stop = types.threaded(Target) or types.threaded(Source);

        state: Target = undefined,
        deps: Env,

        pub const get = di.get;
        pub const call = di.call;

        pub fn push(ctx: *Self, item: Source.Item) !Flow {
            if (check_stop and ctx.get(Stop).requested()) return .done;
            return ctx.state.push(item, @as(*const Self, ctx));
        }

        pub fn stop(ctx: *const Self, io: Io) void {
            ctx.get(Stop).stop(io);
        }

        fn launch(tasks: anytype, ctx: *Self, src: *const Source) !void {
            try initState(&ctx.state, tasks, @as(*const Self, ctx));
            try tasks.spawn(produce, .{ ctx, src, &tasks.aborted });
        }

        fn produce(ctx: *Self, src: *const Source, aborted: *Io.Event) !void {
            try src.run(ctx);
            if (!aborted.isSet()) try finishState(&ctx.state, @as(*const Self, ctx));
        }
    };
}

/// Initialize each state once in the storage it keeps for the run.
pub fn initState(target: anytype, tasks: anytype, ctx: anytype) !void {
    if (@hasDecl(@TypeOf(target.*), "init")) return target.init(tasks, ctx);
    target.* = .{};
}

pub fn finishState(target: anytype, ctx: anytype) !void {
    if (@hasDecl(@TypeOf(target.*), "finish")) try target.finish(ctx);
}

pub fn pipe(comptime ops: anytype) Pipe {
    const op: Pipe = .custom(struct {
        pub fn For(In: type) type {
            const layout = types.chain(In, ops);
            return struct {
                pub const Output = layout.Output;
                pub const threaded = layout.threaded;
                children: layout.Tuple,

                pub fn init(self: *@This(), tasks: anytype, ctx: anytype) !void {
                    inline for (&self.children, 0..) |*child, i|
                        try initState(child, tasks, at(&self.children, i + 1, ctx));
                }

                pub fn push(self: *@This(), item: In, ctx: anytype) !Flow {
                    return at(&self.children, 0, ctx).push(item);
                }

                pub fn finish(self: *@This(), ctx: anytype) !void {
                    inline for (&self.children, 0..) |*child, i|
                        try finishState(child, at(&self.children, i + 1, ctx));
                }
            };
        }
    });
    return op.withMetadata("name", "pipe");
}

// A position in a pipe. The last position sends to the enclosing pipe.
fn at(children: anytype, comptime i: usize, parent: anytype) Context(@TypeOf(children), i, @TypeOf(parent)) {
    return .{ .children = children, .parent = parent };
}

fn Context(Children: type, comptime i: usize, Parent: type) type {
    return struct {
        children: Children,
        parent: Parent,

        pub fn push(ctx: @This(), item: anytype) !Flow {
            if (i == ctx.children.len) return ctx.parent.push(item);
            return ctx.children[i].push(item, at(ctx.children, i + 1, ctx.parent));
        }

        pub const call = di.call;

        pub fn get(ctx: @This(), T: type) T {
            return ctx.parent.get(T);
        }

        pub fn stop(ctx: @This(), io: Io) void {
            ctx.parent.stop(io);
        }
    };
}

// Newest first so replacing a key can also change its value type.
const Metadata = struct {
    entries: []const type = &.{},

    fn put(comptime self: Metadata, comptime key: []const u8, comptime value: anytype) Metadata {
        const Entry = struct {
            const name = key;
            const data = value;
        };
        return .{ .entries = &[_]type{Entry} ++ self.entries };
    }

    fn lookup(comptime self: Metadata, comptime key: []const u8) type {
        for (self.entries) |Entry| if (std.mem.eql(u8, Entry.name, key)) return Entry;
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
pub fn runTasks(ctx: anytype, comptime launch: anytype, args: anytype) !void {
    const io = ctx.get(Io);
    const E = types.TaskErrors(launch, @TypeOf(.{ctx} ++ args));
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
        ctx.get(Stop).stop(io);
    }
    // A running child may trigger cancellation while its siblings are
    // still being started. Keep the request pending until the first await.
    {
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        try @call(.auto, launch, .{ &tasks, ctx } ++ args);
    }
    for (0..tasks.count) |_| try (try tasks.jobs.await()).result;
    try io.checkCancel();
}

/// Several children can push into one destination. They share its stop
/// answer. A single child stopping ends only that child's input.
pub fn Join(comptime n: usize, comptime threaded: bool) type {
    const shared = threaded and n > 1;
    const Guard = struct {
        mutex: Io.Mutex = .init,
        active: std.atomic.Value(usize) = .init(n),
        ended: [n]std.atomic.Value(bool) = @splat(.init(false)),
    };
    return struct {
        const Self = @This();
        guard: if (shared) Guard else void = if (shared) .{} else {},
        closed: if (shared) std.atomic.Value(bool) else bool = if (shared) .init(false) else false,

        pub fn stopped(self: *Self) bool {
            return if (shared) self.closed.load(.acquire) else self.closed;
        }

        pub fn to(self: *Self, i: usize, parent: anytype) Output(@TypeOf(parent)) {
            if (n == 1) return parent;
            return .{ .join = self, .i = i, .parent = parent };
        }

        fn Output(Parent: type) type {
            if (n == 1) return Parent;
            return struct {
                join: *Self,
                i: usize,
                parent: Parent,

                pub fn push(ctx: @This(), item: anytype) !Flow {
                    const j = ctx.join;
                    const io = if (shared) ctx.get(Io) else {};
                    if (shared) try j.guard.mutex.lock(io);
                    defer if (shared) j.guard.mutex.unlock(io);
                    if (j.stopped()) return .done;
                    errdefer if (shared) j.closed.store(true, .release);
                    if (try ctx.parent.push(item) == .more) return .more;
                    if (shared) {
                        j.closed.store(true, .release);
                        ctx.parent.stop(io);
                    } else j.closed = true;
                    return .done;
                }

                pub const call = di.call;

                pub fn get(ctx: @This(), T: type) T {
                    return ctx.parent.get(T);
                }

                pub fn stop(ctx: @This(), io: Io) void {
                    if (shared) {
                        const guard = &ctx.join.guard;
                        if (guard.ended[ctx.i].swap(true, .acq_rel)) return;
                        if (guard.active.fetchSub(1, .acq_rel) != 1) return;
                    }
                    ctx.parent.stop(io);
                }
            };
        }
    };
}
