//! A Pipe is a compile-time definition. Only its execution state lives at runtime.
const std = @import("std");
const Io = std.Io;
const di = @import("di.zig");
const sources = @import("source.zig");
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
        return .custom(struct {
            pub const state = initial;
            pub const apply = f;
        });
    }

    /// A custom pipe declares push, and optionally state, Output and finish.
    pub fn custom(Implementation: type) Pipe {
        @setEvalBranchQuota(100_000);
        return .{ .implementation = Implementation };
    }

    pub fn withMetadata(comptime self: Pipe, comptime key: []const u8, comptime value: anytype) Pipe {
        return .{ .implementation = self.implementation, .metadata = self.metadata.put(key, value) };
    }

    pub fn run(comptime self: Pipe, source: anytype, deps: anytype) !void {
        @setEvalBranchQuota(100_000);
        const Source = di.Value(@TypeOf(source));
        const Target = types.Target(self, Source, @TypeOf(deps));
        var event: Io.Event = .unset;
        const bindings = deps ++ .{Stop{ .event = &event }};
        const Plan = di.Plan(@TypeOf(bindings));
        const Runner = Run(Source, Target, Plan.Tuple);
        var ctx: Runner = undefined;
        const end: *const Runner = &ctx;

        var plan: Plan = .{};
        defer plan.unwind(bindings, &ctx);
        try plan.resolve(bindings, &ctx);

        var src: Source = undefined;
        try sources.acquire(source, &src, end);
        defer sources.release(source, &src, end);
        try ctx.pipe.acquire(end);
        defer ctx.pipe.release(end);

        if (comptime Target.threaded) return runTasks(&ctx, Runner.launch, .{&src});
        try src.run(&ctx);
        try ctx.pipe.finish(end);
    }
};

/// Sources push into the root pipe. The final sink only gets read access.
fn Run(Source: type, Target: type, Env: type) type {
    return struct {
        const Self = @This();
        const check_stop = Target.threaded or types.threaded(Source);
        pipe: Target,
        deps: Env,

        pub const get = di.get;
        pub const call = di.call;

        pub fn push(ctx: *Self, item: Source.Item) !Flow {
            if (check_stop and ctx.get(Stop).requested()) return .done;
            return ctx.pipe.push(item, @as(*const Self, ctx));
        }

        fn stop(ctx: *const Self, io: Io) void {
            ctx.get(Stop).stop(io);
        }

        fn launch(tasks: anytype, ctx: *Self, src: *Source) !void {
            try ctx.pipe.launch(tasks, @as(*const Self, ctx));
            try tasks.spawn(produce, .{ ctx, src, &tasks.aborted });
        }

        fn produce(ctx: *Self, src: *Source, aborted: *Io.Event) !void {
            try src.run(ctx);
            if (!aborted.isSet()) try ctx.pipe.finish(@as(*const Self, ctx));
        }
    };
}

/// One occurrence of a declaration. Only its data lives at runtime.
pub fn Instance(Impl: type, In: type) type {
    const is_step = @hasDecl(Impl, "apply");
    const initial = if (@hasDecl(Impl, "state")) Impl.state else {};
    const State = di.Value(@TypeOf(initial));
    return struct {
        const Self = @This();
        pub const Output = if (is_step) types.stepOutput(Impl.apply, State, In) else types.output(Impl, In);
        pub const threaded = types.threaded(Impl);

        state: State,
        stopped: if (is_step) bool else void,

        pub fn acquire(self: *Self, ctx: anytype) !void {
            if (is_step) self.stopped = false;
            try di.acquire(initial, &self.state, ctx);
        }

        pub fn release(self: *Self, ctx: anytype) void {
            di.release(initial, &self.state, ctx);
        }

        pub fn launch(self: *Self, tasks: anytype, ctx: anytype) !void {
            if (threaded) try Impl.launch(&self.state, tasks, ctx);
        }

        pub fn push(self: *Self, item: In, ctx: anytype) !Flow {
            if (!is_step) return Impl.push(&self.state, item, ctx);
            if (self.stopped) return .done;
            const result = Impl.apply(&self.state, item, ctx);
            self.stopped = result.flow == .done;
            if (result.item) |value| {
                if (@TypeOf(value) != void and try ctx.push(value) == .done) return .done;
            }
            return result.flow;
        }

        pub fn finish(self: *Self, ctx: anytype) !void {
            if (@hasDecl(Impl, "finish")) try Impl.finish(&self.state, ctx);
        }
    };
}

pub fn acquireChildren(ctx: anytype, children: anytype) !void {
    var ready: usize = 0;
    errdefer inline for (0..children.len) |n| {
        const i = children.len - 1 - n;
        if (i < ready) children[i].release(ctx);
    };
    inline for (children) |*child| {
        try child.acquire(ctx);
        ready += 1;
    }
}

pub fn releaseChildren(ctx: anytype, children: anytype) void {
    inline for (0..children.len) |n| children[children.len - 1 - n].release(ctx);
}

pub fn pipe(comptime ops: anytype) Pipe {
    const op: Pipe = .custom(struct {
        pub fn For(In: type) type {
            const layout = types.chain(In, ops);
            const Children = layout.Tuple;
            return struct {
                pub const state = di.Resource(Children){ .callbacks = @This() };
                pub const Output = layout.Output;
                pub const threaded = layout.threaded;

                pub const acquire = acquireChildren;
                pub const release = releaseChildren;

                pub fn launch(children: *Children, tasks: anytype, ctx: anytype) !void {
                    inline for (children, 0..) |*child, i|
                        try child.launch(tasks, at(children, i + 1, ctx));
                }

                pub fn push(children: *Children, item: In, ctx: anytype) !Flow {
                    return at(children, 0, ctx).push(item);
                }

                pub fn finish(children: *Children, ctx: anytype) !void {
                    inline for (children, 0..) |*child, i|
                        try child.finish(at(children, i + 1, ctx));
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
