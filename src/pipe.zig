//! A Pipe is a compile-time definition. Only its execution state lives at runtime.
const std = @import("std");
const Io = std.Io;
const di = @import("di.zig");
const types = @import("utils.zig");
const source = @import("source.zig");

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
        const Source = @TypeOf(src);
        const Target = types.Target(self, Source, @TypeOf(deps));
        var p: Target = undefined;
        var event: Io.Event = .unset;
        const stop = Stop{ .event = &event };
        const env = deps ++ .{stop};
        comptime di.assertDependencies(@TypeOf(env));

        const Feed = source.Feed(Source, Target, @TypeOf(env));
        const feed = Feed{ .src = &src, .target = &p, .ctx = .{ .deps = &env } };
        if (Feed.threaded) return runTasks(feed.ctx.get(Io), stop, Feed.launch, .{&feed});
        try create(&p, {}, feed.ctx);
        try src.run(feed.ctx, &feed);
        try finishChild(&p, feed.ctx);
    }
};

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

                pub fn initInPlace(self: *@This(), tasks: anytype, down: anytype) !void {
                    inline for (&self.children, 0..) |*child, i|
                        try create(child, tasks, next(&self.children, i + 1, down));
                }

                pub fn push(self: *@This(), item: In, down: anytype) !Flow {
                    return next(&self.children, 0, down).push(item);
                }

                pub fn finish(self: *@This(), down: anytype) !void {
                    inline for (&self.children, 0..) |*child, i|
                        try finishChild(child, next(&self.children, i + 1, down));
                }
            };
        }
    });

    return op.withMetadata("name", "pipe");
}

// Each operator sees the rest of its tuple as a single push.
fn next(ops: anytype, comptime i: usize, down: anytype) Next(@TypeOf(ops), i, @TypeOf(down)) {
    if (i == ops.len) return down;
    return .{ .ops = ops, .down = down };
}

fn Next(Ops: type, comptime i: usize, Down: type) type {
    if (i == types.fields(std.meta.Child(Ops)).len) return Down;
    return struct {
        ops: Ops,
        down: Down,

        pub const call = di.call;

        pub fn get(self: @This(), T: type) T {
            return self.down.get(T);
        }

        pub fn stop(self: @This(), io: Io) void {
            self.down.stop(io);
        }

        pub fn push(self: @This(), item: anytype) !Flow {
            return self.ops[i].push(item, next(self.ops, i + 1, self.down));
        }
    };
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

        pub fn to(self: *Self, i: usize, down: anytype) Output(@TypeOf(down)) {
            if (n == 1) return down;
            return .{ .join = self, .i = i, .down = down };
        }

        fn Output(Down: type) type {
            if (n == 1) return Down;
            return struct {
                join: *Self,
                i: usize,
                down: Down,

                pub fn push(out: @This(), item: anytype) !Flow {
                    const j = out.join;
                    if (shared) try j.mutex.lock(j.io);
                    defer if (shared) j.mutex.unlock(j.io);
                    if (j.stopped()) return .done;
                    errdefer if (shared) j.closed.store(true, .release);
                    const flow = try out.down.push(item);
                    if (flow == .done) {
                        if (shared) {
                            j.closed.store(true, .release);
                            out.down.stop(j.io);
                        } else j.closed = true;
                    }
                    return flow;
                }

                pub const call = di.call;

                pub fn get(out: @This(), T: type) T {
                    return out.down.get(T);
                }

                pub fn stop(out: @This(), io: Io) void {
                    const j = out.join;
                    if (shared) {
                        if (j.ended[out.i].swap(true, .acq_rel)) return;
                        if (j.active.fetchSub(1, .acq_rel) != 1) return;
                    }
                    out.down.stop(io);
                }
            };
        }
    };
}
