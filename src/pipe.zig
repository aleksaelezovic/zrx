//! Pipe declarations are compile-time values. Each run owns fresh state.
const std = @import("std");
const di = @import("di.zig");
const types = @import("utils.zig");
const tasks = @import("workers.zig");
const sources = @import("source.zig");

pub fn Step(T: type) type {
    return union(enum) {
        item: T,
        end,
        pub const Item = T;
    };
}

pub const Pipe = struct {
    implementation: type,
    metadata: Metadata = .{},

    /// A custom push receives state, Step(In), dependencies and the output.
    /// Forward .end once when finished. A sink declares .output = void.
    pub fn init(comptime config: anytype) Pipe {
        const C = @TypeOf(config);
        return .{ .implementation = struct {
            pub const state = if (@hasField(C, "state")) config.state else {};
            pub const output = if (@hasField(C, "output")) config.output else null;
            pub const push = config.push;
            const stopped = if (@hasField(C, "stopped")) config.stopped else null;
            pub const start = if (@hasField(C, "start")) config.start else null;
        } };
    }

    /// A step receives only items. Return ?T to emit or skip, or void for a sink.
    /// For a wrapped handler, inspect its last argument to check error handling.
    pub fn step(comptime config: anytype) Pipe {
        const initial = if (@hasField(@TypeOf(config), "state")) config.state else {};
        const State = di.Value(@TypeOf(initial));
        const Adapter = struct {
            fn output(In: type, Env: type) type {
                if (types.fallible(In)) {
                    const item = if (@hasField(@TypeOf(config), "handler"))
                        types.parameter(config.handler, 1)
                    else
                        types.parameter(config.step, 2);
                    types.assertHandled(In, item);
                }
                const R = di.Output(config.step, &.{ *State, In, *const Env });
                if (R == void) return void;
                if (@typeInfo(R) != .optional) @compileError("step expects ?T or void");
                if (@typeInfo(R).optional.child == void) @compileError("a step sink must return void");
                return @typeInfo(R).optional.child;
            }
            fn push(state: *State, input: anytype, env: anytype, out: anytype) void {
                const T = output(@TypeOf(input).Item, @TypeOf(env.*));
                switch (input) {
                    .end => if (T != void) out.push(.end),
                    .item => |v| {
                        const result = env.invoke(.always_inline, config.step, .{ state, v, env });
                        if (T != void) if (result) |item| out.push(.{ .item = item });
                    },
                }
            }
        };
        return .init(.{ .state = initial, .output = Adapter.output, .push = Adapter.push });
    }

    pub fn withMetadata(comptime self: Pipe, comptime key: []const u8, comptime value: anytype) Pipe {
        return .{ .implementation = self.implementation, .metadata = self.metadata.put(key, value) };
    }

    pub inline fn push(comptime self: Pipe, state: anytype, input: anytype, env: anytype, out: anytype) void {
        const result = env.invoke(.always_inline, self.implementation.push, .{ state, input, env, out });
        if (@TypeOf(result) != void) @compileError("push must return void: emit a typed error item instead");
    }

    pub fn stopped(comptime self: Pipe, state: anytype) bool {
        const f = self.implementation.stopped;
        return if (@TypeOf(f) == @TypeOf(null)) false else f(state);
    }

    pub fn run(comptime self: Pipe, source: anytype, deps: anytype) !void {
        @setEvalBranchQuota(100_000);
        const Source = di.Value(@TypeOf(source));
        comptime types.assertRun(self, Source, @TypeOf(deps));
        const Env = di.Env(@TypeOf(deps));
        const parallel = comptime types.parallel(&.{self});
        const order = di.orderOf(deps);
        const initial = types.Initial(self, Source.Item, Env).value;
        const State = di.Value(@TypeOf(initial));
        var env: Env = undefined;
        try di.acquireAll(deps, &env.deps, &env, &order);
        defer di.releaseAll(deps, &env.deps, &env, &order);
        if (comptime Env.has(*Cancellation)) if (env.get(*Cancellation).isCanceled()) return error.Canceled;

        var src: Source = undefined;
        try di.acquire(source, &src, &env);
        defer di.release(source, &src, &env);
        var state: State = undefined;
        try di.acquire(initial, &state, &env);
        defer di.release(initial, &state, &env);

        const Out = struct {
            e: *const Env,
            s: *State,
            tail: if (parallel) tasks.Root else void,
            ended: bool = false,

            fn canceled(o: *const @This()) bool {
                if (parallel and o.tail.scope.finished.isSet()) return true;
                if (comptime Env.has(*Cancellation)) return o.e.get(*Cancellation).isCanceled();
                return false;
            }
            pub fn stopped(o: *const @This()) bool {
                return o.ended or o.canceled() or (parallel and o.tail.scope.input.isSet());
            }
            pub inline fn push(o: *@This(), input: Step(Source.Item)) void {
                if (o.ended or o.canceled()) return;
                if (parallel and input == .item and o.tail.scope.input.isSet()) return;
                self.push(o.s, input, o.e, o.tail);
                o.ended = input == .end or self.stopped(o.s);
            }
            pub fn wait(o: *@This(), io: std.Io) !void {
                if (o.stopped()) return;
                if (parallel) return o.tail.scope.input.wait(io);
                if (comptime Env.has(*Cancellation)) return o.e.get(*Cancellation).wait(io);
                @compileError("a waiting source needs a worker or cancellation token");
            }
            fn produce(o: *@This(), ptr: *Source) !void {
                if (comptime parallel or Env.has(*Cancellation)) if (o.canceled()) return error.Canceled;
                o.ended = self.stopped(o.s);
                if (Source == sources.Producer(Source.Item, Source.run)) {
                    try o.e.call(Source.run, .{o});
                } else {
                    const params = @typeInfo(@TypeOf(Source.run)).@"fn".param_types;
                    if (params.len < 2) @compileError("source run expects self and out after any dependencies");
                    const receiver = if (params[params.len - 2] == Source) ptr.* else ptr;
                    try o.e.call(Source.run, .{ receiver, o });
                }
                o.push(.end);
            }
        };
        if (parallel) {
            const io = env.get(std.Io);
            var scope = tasks.Scope{ .io = io };
            var out = Out{ .s = &state, .e = &env, .tail = .{ .scope = &scope } };
            errdefer scope.group.cancel(io);
            if (comptime Env.has(*Cancellation)) try scope.watch(env.get(*Cancellation));
            try self.implementation.start(&state, @as(*const Env, &env), out.tail);
            try scope.run(Out.produce, .{ &out, &src });
        } else {
            var out = Out{ .s = &state, .e = &env, .tail = {} };
            try out.produce(&src);
        }
        if (comptime Env.has(*Cancellation)) if (env.get(*Cancellation).isCanceled()) return error.Canceled;
    }
};

/// Only a task boundary may own state used from another thread.
pub fn pipe(comptime ops: anytype) Pipe {
    @setEvalBranchQuota(100_000);
    const children = comptime types.pipes(ops, .pipe);
    const Chain = struct {
        fn State(In: type, Env: type) type {
            return types.States(&children, In, Env, true);
        }
        fn output(In: type, Env: type) type {
            var T = In;
            for (children, 0..) |child, i| {
                T = types.output(child, T, Env);
                if (T == void and i + 1 < children.len) {
                    const name = child.metadata.get("name");
                    const label: []const u8 = if (@typeInfo(@TypeOf(name)) == .pointer) name else "this pipe";
                    @compileError("nothing can follow " ++ label ++ ": it is a sink");
                }
            }
            return T;
        }

        fn stopped(s: anytype) bool {
            return stoppedFrom(s, 0, {});
        }
        fn stoppedFrom(s: anytype, comptime from: usize, out: anytype) bool {
            inline for (from..children.len) |i| {
                if (children[i].stopped(&s.items[i])) return true;
                if (comptime types.parallel(&.{children[i]})) return false;
            }
            return @TypeOf(out) != void and out.stopped();
        }
        fn Next(comptime i: usize, T: type, States: type, Env: type, Down: type) type {
            return struct {
                s: States,
                e: Env,
                out: Down,
                pub fn link(n: @This()) @TypeOf(n.out.link()) {
                    return n.out.link();
                }
                pub fn bindInput(n: *@This(), channel: *std.Io.TypeErasedQueue) void {
                    n.out.bindInput(channel);
                }
                pub fn retire(n: @This()) void {
                    if (Down != void) n.out.retire();
                }
                pub fn stopped(n: @This()) bool {
                    return stoppedFrom(n.s, i, n.out);
                }
                pub fn push(n: @This(), input: Step(T)) void {
                    if (input == .end) n.retire();
                    if (i == children.len) return n.out.push(input);
                    if (!children[i].stopped(&n.s.items[i])) children[i].push(&n.s.items[i], input, n.e, n.next());
                }
                fn next(n: @This()) Next(i + 1, types.output(children[i], T, @TypeOf(n.e.*)), States, Env, Down) {
                    return .{ .s = n.s, .e = n.e, .out = n.out };
                }
                fn start(n: @This()) std.Io.ConcurrentError!void {
                    if (i == children.len) return;
                    const down = n.next();
                    if (comptime types.parallel(&.{children[i]})) try children[i].implementation.start(&n.s.items[i], n.e, down);
                    try down.start();
                }
            };
        }
        fn push(s: anytype, input: anytype, e: anytype, out: anytype) void {
            const First = Next(0, @TypeOf(input).Item, @TypeOf(s), @TypeOf(e), @TypeOf(out));
            const first = First{ .s = s, .e = e, .out = out };
            first.push(input);
        }
        fn start(s: anytype, e: anytype, out: anytype) std.Io.ConcurrentError!void {
            const First = Next(0, @TypeOf(s.*).Input, @TypeOf(s), @TypeOf(e), @TypeOf(out));
            const first = First{ .s = s, .e = e, .out = out };
            try first.start();
        }
    };
    const p: Pipe = .init(.{ .state = Chain.State, .output = Chain.output, .push = Chain.push, .stopped = Chain.stopped, .start = if (types.parallel(&children)) Chain.start else null });
    return p.withMetadata("name", "pipe");
}

pub const Cancellation = struct {
    event: std.Io.Event = .unset,
    pub fn cancel(self: *Cancellation, io: std.Io) void {
        self.event.set(io);
    }
    pub fn isCanceled(self: *const Cancellation) bool {
        return self.event.isSet();
    }
    pub fn wait(self: *Cancellation, io: std.Io) std.Io.Cancelable!void {
        try self.event.wait(io);
        return error.Canceled;
    }
};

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
