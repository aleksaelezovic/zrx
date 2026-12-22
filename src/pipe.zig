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

    pub fn step(comptime initial: anytype, comptime f: anytype) Pipe {
        const Value = di.Value(@TypeOf(initial));
        const State = struct {
            value: Value,
            stopped: bool,

            pub fn acquire(s: *@This(), ctx: anytype) !void {
                s.stopped = false;
                try di.acquire(initial, &s.value, ctx);
            }

            pub fn release(s: *@This(), ctx: anytype) void {
                di.release(initial, &s.value, ctx);
            }
        };
        return .custom(struct {
            pub const state = di.Resource(State){};

            pub fn Output(In: type) type {
                return types.stepOutput(f, Value, In);
            }

            pub fn push(s: *State, item: anytype, ctx: anytype) !Flow {
                if (s.stopped) return .done;
                const result = f(&s.value, item, ctx);
                if (result.flow == .done) s.stopped = true;
                if (result.item) |value| {
                    if (@TypeOf(value) != void and try ctx.push(value) == .done) return .done;
                }
                return result.flow;
            }
        });
    }

    /// A custom pipe declares push, and optionally state, Output and finish.
    pub fn custom(Implementation: type) Pipe {
        // Long operator tuples can exceed Zig's default evaluation limit.
        @setEvalBranchQuota(100_000);
        return .{ .implementation = Implementation };
    }

    pub fn withMetadata(comptime self: Pipe, comptime key: []const u8, comptime value: anytype) Pipe {
        return .{ .implementation = self.implementation, .metadata = self.metadata.put(key, value) };
    }

    pub fn run(comptime self: Pipe, source: anytype, deps: anytype) !void {
        // A pipe declared outside run has a separate compile-time evaluation.
        @setEvalBranchQuota(100_000);
        const Source = di.Value(@TypeOf(source));
        const Impl = types.Target(self, Source, @TypeOf(deps));
        const initial = comptime types.initial(Impl);

        const Env = @Tuple(types.fields(di.Values(@TypeOf(deps))) ++ .{Stop});
        comptime var needs: [deps.len][]const type = @splat(&.{});
        inline for (deps, 0..) |dep, i| {
            if (comptime di.isResource(@TypeOf(dep))) needs[i] = dep.needs;
        }
        const order = comptime types.dependencyOrder(Env, &needs);
        const Runner = Run(Source, Impl, Env);
        var event: Io.Event = .unset;
        var ctx: Runner = undefined;
        ctx.deps[deps.len] = .{ .event = &event };
        const end: *const Runner = &ctx;

        try di.acquireAll(deps, &ctx.deps, end, &order);
        defer di.releaseAll(deps, &ctx.deps, end, &order);

        var src: Source = undefined;
        try di.acquire(source, &src, end);
        defer di.release(source, &src, end);

        try di.acquire(initial, &ctx.state, end);
        defer di.release(initial, &ctx.state, end);

        if (comptime types.threaded(Impl)) return runTasks(&ctx, Runner.launch, .{&src});
        try src.run(&ctx);
        try finishPipe(Impl, &ctx.state, end);
    }
};

/// The source pushes through the mutable context. A read-only pointer to
/// the same run gives sinks DI and stop control without a path back upstream.
fn Run(Source: type, Target: type, Env: type) type {
    return struct {
        const Self = @This();
        const check_stop = types.threaded(Target) or types.threaded(Source);

        state: di.Value(@TypeOf(types.initial(Target))),
        deps: Env,

        pub const get = di.get;
        pub const call = di.call;

        pub fn push(ctx: *Self, item: Source.Item) !Flow {
            if (check_stop and ctx.get(Stop).requested()) return .done;
            return Target.push(&ctx.state, item, @as(*const Self, ctx));
        }

        fn stop(ctx: *const Self, io: Io) void {
            ctx.get(Stop).stop(io);
        }

        fn launch(tasks: anytype, ctx: *Self, src: *Source) !void {
            try Target.launch(&ctx.state, tasks, @as(*const Self, ctx));
            try tasks.spawn(produce, .{ ctx, src, &tasks.aborted });
        }

        fn produce(ctx: *Self, src: *Source, aborted: *Io.Event) !void {
            try src.run(ctx);
            if (!aborted.isSet()) try finishPipe(Target, &ctx.state, @as(*const Self, ctx));
        }
    };
}

pub fn finishPipe(Impl: type, state: anytype, ctx: anytype) !void {
    if (@hasDecl(Impl, "finish")) try Impl.finish(state, ctx);
}

pub fn pipe(comptime ops: anytype) Pipe {
    const op: Pipe = .custom(struct {
        pub fn For(In: type) type {
            const chain = types.chain(In, ops);
            const State = chain.State;
            return struct {
                pub const Output = chain.Output;
                pub const threaded = chain.threaded;
                pub const state = di.Resource(State){ .implementation = chain };

                pub fn push(s: *State, item: In, ctx: anytype) !Flow {
                    return at(chain, 0, s, ctx).push(item);
                }

                pub fn finish(s: *State, ctx: anytype) !void {
                    inline for (chain.children, 0..) |Child, i|
                        try finishPipe(Child, &s[i], at(chain, i + 1, s, ctx));
                }

                pub fn launch(s: *State, tasks: anytype, ctx: anytype) !void {
                    inline for (chain.children, 0..) |Child, i| {
                        if (comptime types.threaded(Child)) try Child.launch(&s[i], tasks, at(chain, i + 1, s, ctx));
                    }
                }
            };
        }
    });
    return op.withMetadata("name", "pipe");
}

// The context for position i pushes into that pipe or, at the end, its parent.
fn at(Chain: type, comptime i: usize, states: *Chain.State, parent: anytype) Context(Chain, i, @TypeOf(parent)) {
    return .{ .states = states, .parent = parent };
}

fn Context(Chain: type, comptime i: usize, Parent: type) type {
    return struct {
        states: *Chain.State,
        parent: Parent,

        pub fn push(ctx: @This(), item: anytype) !Flow {
            if (i == Chain.children.len) return ctx.parent.push(item);
            return Chain.children[i].push(&ctx.states[i], item, at(Chain, i + 1, ctx.states, ctx.parent));
        }

        pub const call = di.call;

        pub fn get(ctx: @This(), T: type) T {
            return ctx.parent.get(T);
        }

        fn stop(ctx: @This(), io: Io) void {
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

// A worker stops its own input. A join propagates this when all paths stop.
pub fn stopInput(ctx: anytype, io: Io) void {
    ctx.stop(io);
}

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
    const Guard = if (shared) struct {
        mutex: Io.Mutex = .init,
        active: std.atomic.Value(usize) = .init(n),
        ended: [n]std.atomic.Value(bool) = @splat(.init(false)),
    } else struct {};
    return struct {
        const Self = @This();
        guard: Guard = .{},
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

                fn stop(ctx: @This(), io: Io) void {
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
