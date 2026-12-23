//! Bounded work sharing. The caller joins all tasks before releasing any resources.
const std = @import("std");
const Io = std.Io;
const atomic = std.atomic.Value;
const di = @import("di.zig");
const types = @import("utils.zig");
const core = @import("pipe.zig");
const Pipe = core.Pipe;

const Step = core.Step;

/// A group reuses its child pipes in state order, including synchronous children.
pub const Workers = union(enum) {
    pool: usize,
    group: []const Pipe,

    fn launch(comptime jobs: Workers, state: anytype, scope: *Scope, env: anytype) Io.ConcurrentError!void {
        switch (jobs) {
            .pool => |n| for (0..n) |i| try scope.spawn(@TypeOf(state.*).work, .{ state, i, env }),
            .group => |pipes| inline for (pipes, 0..) |pipe, i| {
                if (pipe.implementation.jobs) |child| try child.launch(&state.items[i], scope, env);
            },
        }
    }
};

pub fn combine(comptime children: []const Pipe) ?Workers {
    for (children) |child| if (child.implementation.jobs != null) return .{ .group = children };
    return null;
}

pub const Scope = struct {
    io: Io,
    group: Io.Group = .init,
    input: Io.Event = .unset,
    finished: Io.Event = .unset,
    active: atomic(usize) = .init(0),
    canceled: atomic(bool) = .init(false),

    fn fail(s: *Scope, _: Io.Cancelable) void {
        s.canceled.store(true, .release);
        s.finished.set(s.io);
    }

    // The group is acquired last, so user resources have the full Io capacity.
    pub fn acquire(s: *Scope, comptime jobs: Workers, state: anytype, env: anytype) !void {
        s.* = .{ .io = env.get(Io) };
        errdefer s.group.cancel(s.io);
        if (comptime @TypeOf(env.*).has(*core.Cancellation))
            try s.group.concurrent(s.io, watchToken, .{ s, env.get(*core.Cancellation) });
        try jobs.launch(state, s, env);
    }

    pub fn release(s: *Scope) void {
        s.group.cancel(s.io);
    }

    fn spawn(s: *Scope, comptime f: anytype, args: anytype) !void {
        const Task = struct {
            fn run(scope: *Scope, params: @TypeOf(args)) void {
                @call(.auto, f, params) catch |err| scope.fail(err);
                if (scope.active.fetchSub(1, .acq_rel) == 1) scope.finished.set(scope.io);
            }
        };
        _ = s.active.fetchAdd(1, .monotonic);
        errdefer _ = s.active.fetchSub(1, .monotonic);
        try s.group.concurrent(s.io, Task.run, .{ s, args });
    }

    fn watchToken(s: *Scope, token: *core.Cancellation) void {
        token.wait(s.io) catch {
            if (token.isCanceled()) s.fail(error.Canceled);
        };
    }

    /// Only the producer can fail with an application error. Keep its exact
    /// result until all tasks have joined, including on cancellation.
    pub fn run(s: *Scope, comptime produce: anytype, args: anytype) !void {
        const Result = @TypeOf(@call(.auto, produce, args));
        const Source = struct {
            fn run(result: *Result, params: @TypeOf(args)) Io.Cancelable!void {
                result.* = @call(.auto, produce, params);
                result.* catch return error.Canceled;
            }
        };
        var result: Result = {};
        try s.spawn(Source.run, .{ &result, args });
        const status = s.finished.wait(s.io);
        if (status == error.Canceled) s.finished.set(s.io);
        s.group.cancel(s.io);
        try result;
        try status;
        try s.io.checkCancel();
        if (s.canceled.load(.acquire)) return error.Canceled;
    }
};

pub const Root = struct {
    scope: *Scope,
    input: ?*Io.TypeErasedQueue = null,
    pub fn bindInput(r: *Root, channel: *Io.TypeErasedQueue) void {
        r.input = channel;
    }
    pub fn link(r: Root) Root {
        return r;
    }
    pub fn retain(_: Root) void {}
    pub fn release(_: Root) void {}
    pub fn stopped(r: Root) bool {
        return r.scope.finished.isSet();
    }
    pub fn retire(r: Root) void {
        if (r.input) |q| q.close(r.scope.io);
        r.scope.input.set(r.scope.io);
    }
};

/// A bounded queue. The remaining pipe runs on its single worker.
pub fn queue(comptime capacity: usize) Pipe {
    if (capacity == 0) @compileError("queue needs a positive capacity");
    return pool(capacity, 1, null).withMetadata("name", "queue");
}

/// Each worker has its own synchronous pipe. Output is serialized, in completion order.
pub fn concurrent(comptime n: usize, comptime ops: anytype) Pipe {
    if (n == 0) @compileError("concurrent needs a positive worker count");
    const child = if (types.isTuple(@TypeOf(ops))) core.pipe(ops) else ops;
    if (child.implementation.jobs != null) @compileError("concurrent expects synchronous workers");
    return pool(n, n, child).withMetadata("name", "concurrent");
}

fn pool(comptime capacity: usize, comptime count: usize, comptime body: ?Pipe) Pipe {
    const Pool = struct {
        fn output(In: type, Env: type) type {
            return if (body) |child| types.output(child, In, Env) else In;
        }
        fn State(In: type, Env: type, Out: type) type {
            if (!Env.has(Io)) @compileError("queue and concurrent need std.Io in run dependencies");
            if (@sizeOf(In) == 0) @compileError("queue and concurrent need nonempty input items");
            const initial = if (body) |child| types.Initial(child, In, Env, void).value else {};
            const T = output(In, Env);
            return struct {
                const Self = @This();
                out: Out,
                buffer: [capacity]In = undefined,
                q: Io.Queue(In) = undefined,
                local: [count]di.Value(@TypeOf(initial)) = undefined,

                wanting: atomic(usize) = .init(count),
                remaining: atomic(usize) = .init(count),
                closed: atomic(bool) = .init(false),
                lock: Io.Mutex = .init,

                pub fn acquire(s: *Self, env: anytype) !void {
                    s.* = .{ .out = s.out };
                    s.q = .init(&s.buffer);
                    var ready: usize = 0;
                    errdefer s.releaseFirst(env, ready);
                    for (&s.local) |*st| {
                        try di.acquire(initial, st, env);
                        ready += 1;
                    }
                    s.out.link().retain();
                }

                pub fn release(s: *Self, env: anytype) void {
                    s.q.close(env.get(Io));
                    s.releaseFirst(env, count);
                }

                fn releaseFirst(s: *Self, env: anytype, ready: usize) void {
                    for (0..ready) |i| di.release(initial, &s.local[ready - i - 1], env);
                }

                pub fn work(s: *Self, i: usize, env: *const Env) Io.Cancelable!void {
                    const out = s.out;
                    const Gate = struct {
                        state: *Self,
                        down: Out,
                        retired: *bool,

                        pub fn retire(g: @This()) void {
                            if (g.retired.*) return;
                            g.retired.* = true;
                            if (g.state.wanting.fetchSub(1, .acq_rel) == 1) {
                                g.down.link().retire();
                            }
                        }
                        pub fn stopped(g: @This()) bool {
                            return g.state.closed.load(.acquire) or g.down.link().scope.finished.isSet();
                        }

                        pub fn push(g: @This(), step: Step(T)) void {
                            if (step == .end) return g.retire();
                            const scope = g.down.link().scope;
                            if (count > 1) g.state.lock.lock(scope.io) catch |err| return scope.fail(err);
                            defer if (count > 1) g.state.lock.unlock(scope.io);
                            if (g.stopped()) return;
                            g.down.push(step);
                            if (g.down.stopped()) {
                                g.state.closed.store(true, .release);
                                g.down.link().retire();
                            }
                        }
                    };
                    var retired = false;
                    var downstream = out;
                    downstream.bindInput(&s.q.type_erased);
                    const gate = Gate{ .state = s, .down = downstream, .retired = &retired };
                    const io = env.get(Io);
                    while (!gate.stopped()) {
                        const v = s.q.getOne(io) catch |err| switch (err) {
                            error.Closed => {
                                gate.retire();
                                if (body) |child| child.push(&s.local[i], @as(Step(In), .end), env, gate);
                                break;
                            },
                            error.Canceled => return error.Canceled,
                        };
                        if (gate.stopped()) break;
                        const input = Step(In){ .item = v };
                        if (body) |child| {
                            child.push(&s.local[i], input, env, gate);
                            if (child.stopped(&s.local[i])) break;
                        } else {
                            downstream.push(input);
                            if (downstream.stopped()) {
                                s.closed.store(true, .release);
                                break;
                            }
                        }
                    }
                    gate.retire();
                    if (s.remaining.fetchSub(1, .acq_rel) == 1) {
                        if (T != void and !gate.stopped()) out.push(.end);
                        s.closed.store(true, .release);
                        out.link().release();
                    }
                }
            };
        }

        fn stopped(s: anytype) bool {
            return s.closed.load(.acquire);
        }
        fn push(s: anytype, input: anytype, env: anytype, out: anytype) void {
            const scope = out.link().scope;
            if (scope.finished.isSet()) return;
            const io = env.get(Io);
            switch (input) {
                .end => s.q.close(io),
                .item => |v| s.q.putOne(io, v) catch |err| switch (err) {
                    error.Closed => {},
                    error.Canceled => scope.fail(error.Canceled),
                },
            }
        }
    };
    return .init(.{ .jobs = Workers{ .pool = count }, .state = Pool.State, .output = Pool.output, .push = Pool.push, .stopped = Pool.stopped });
}

/// The caller and each outstanding pool hold a reference. Input demand can
/// end before the last result has been delivered.
pub fn Join(comptime n: usize) type {
    return struct {
        const Self = @This();
        lock: Io.Mutex = .init,
        stopped: atomic(bool) = .init(false),
        refs: atomic(usize) = .init(1),

        live: atomic(usize) = .init(n),
        closed: [n]atomic(bool) = @splat(.init(false)),

        pub fn path(s: *Self, T: type, i: usize, out: anytype) Path(T, @TypeOf(out)) {
            return .{ .shared = s, .i = i, .out = out, .scope = out.link().scope };
        }
        pub fn Path(T: type, Down: type) type {
            return struct {
                shared: *Self,
                i: usize,
                out: Down,
                scope: *Scope,
                input: ?*Io.TypeErasedQueue = null,
                pub fn bindInput(l: *@This(), channel: *Io.TypeErasedQueue) void {
                    l.input = channel;
                }
                pub fn link(l: @This()) @This() {
                    return l;
                }
                pub fn retain(l: @This()) void {
                    _ = l.shared.refs.fetchAdd(1, .monotonic);
                }
                pub fn retire(l: @This()) void {
                    if (l.input) |q| q.close(l.scope.io);
                    if (!l.shared.closed[l.i].swap(true, .acq_rel) and l.shared.live.fetchSub(1, .acq_rel) == 1) l.out.link().retire();
                }
                pub fn release(l: @This()) void {
                    if (l.shared.refs.fetchSub(1, .acq_rel) != 1) return;
                    if (T != void and !l.stopped()) l.out.push(.end);
                    l.out.link().release();
                }
                pub fn stopped(l: @This()) bool {
                    return l.shared.stopped.load(.acquire) or l.scope.finished.isSet();
                }
                pub fn push(l: @This(), step: Step(T)) void {
                    if (step == .end) return l.retire();
                    const io = l.scope.io;
                    l.shared.lock.lock(io) catch |err| return l.scope.fail(err);
                    defer l.shared.lock.unlock(io);
                    if (l.stopped()) return;
                    l.out.push(step);
                    if (l.out.stopped()) {
                        l.shared.stopped.store(true, .release);
                        l.out.link().retire();
                    }
                }
            };
        }
    };
}
