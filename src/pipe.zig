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
            pub const parallel = @hasField(C, "parallel") and config.parallel;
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
        const parallel = self.implementation.parallel;
        const order = di.orderOf(deps);
        const initial = types.Initial(self, Source.Item, Env, if (parallel) tasks.Root else void).value;
        const State = di.Value(@TypeOf(initial));
        var env: Env = undefined;
        try di.acquireAll(deps, &env.deps, &env, &order);
        defer di.releaseAll(deps, &env.deps, &env, &order);
        if (comptime Env.has(*Cancellation)) if (env.get(*Cancellation).isCanceled()) return error.Canceled;

        var src: Source = undefined;
        try di.acquire(source, &src, &env);
        defer di.release(source, &src, &env);
        var state: State = undefined;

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
        var scope: if (parallel) tasks.Scope else void = undefined;
        var out = Out{ .s = &state, .e = &env, .tail = if (parallel) .{ .scope = &scope } else {} };
        if (parallel) state.out = out.tail;
        try di.acquire(initial, &state, out.e);
        defer di.release(initial, &state, out.e);

        if (parallel) {
            const group = di.Resource(tasks.Scope){};
            try group.acquire(&scope, .{ .state = &state, .env = out.e });
            defer group.release(&scope, out.e);
            try scope.run(Out.produce, .{ &out, &src });
        } else try out.produce(&src);
        if (comptime Env.has(*Cancellation)) if (env.get(*Cancellation).isCanceled()) return error.Canceled;
    }
};

/// Compose from the sink back to the source. Each connection is itself a pipe.
pub fn pipe(comptime ops: anytype) Pipe {
    @setEvalBranchQuota(100_000);
    const children = comptime types.pipes(ops, .pipe);
    const result = comptime connect(&children, 0);
    const composite = Pipe{ .implementation = result.implementation };
    return composite.withMetadata("name", "pipe");
}

fn connect(comptime children: []const Pipe, comptime i: usize) Pipe {
    if (i + 1 == children.len) return children[i];
    const Pair = struct {
        const first = children[i];
        const rest = connect(children, i + 1);
        fn output(In: type, Env: type) type {
            const T = types.output(first, In, Env);
            if (T == void) {
                const name = first.metadata.get("name");
                const label: []const u8 = if (@typeInfo(@TypeOf(name)) == .pointer) name else "this pipe";
                @compileError("nothing can follow " ++ label ++ ": it is a sink");
            }
            return types.output(rest, T, Env);
        }

        fn State(In: type, Env: type, Out: type) type {
            const T = types.output(first, In, Env);
            const tail = types.Initial(rest, T, Env, if (rest.implementation.parallel) Out else void).value;
            const Down = Output(T, *di.Value(@TypeOf(tail)), *const Env, Out);
            const head = types.Initial(first, In, Env, if (first.implementation.parallel) Down else void).value;
            const initial = .{ head, tail };
            return struct {
                pub const children_pipes = .{ first, rest };
                out: Out = undefined,
                items: di.Values(@TypeOf(initial)) = undefined,
                pub fn acquire(s: *@This(), env: *const Env) !void {
                    if (first.implementation.parallel) s.items[0].out = .{ .s = &s.items[1], .e = env, .out = s.out };
                    if (rest.implementation.parallel) s.items[1].out = s.out;
                    try di.acquireAll(initial, &s.items, env, null);
                }
                pub fn release(s: *@This(), env: *const Env) void {
                    di.releaseAll(initial, &s.items, env, null);
                }
            };
        }

        fn stopped(s: anytype) bool {
            return first.stopped(&s.items[0]) or (!first.implementation.parallel and rest.stopped(&s.items[1]));
        }

        fn Output(T: type, S: type, E: type, Out: type) type {
            return struct {
                s: S,
                e: E,
                out: Out,
                pub fn link(o: @This()) @TypeOf(o.out.link()) {
                    return o.out.link();
                }
                pub fn bindInput(o: *@This(), q: *std.Io.TypeErasedQueue) void {
                    o.out.bindInput(q);
                }
                pub fn retire(o: @This()) void {
                    if (Out != void) o.out.retire();
                }
                pub fn stopped(o: @This()) bool {
                    return rest.stopped(o.s) or (!rest.implementation.parallel and Out != void and o.out.stopped());
                }
                pub fn push(o: @This(), input: Step(T)) void {
                    if (input == .end) o.retire();
                    if (!rest.stopped(o.s)) rest.push(o.s, input, o.e, o.out);
                }
            };
        }

        fn push(s: anytype, input: anytype, env: anytype, out: anytype) void {
            const T = types.output(first, @TypeOf(input).Item, @TypeOf(env.*));
            const Down = Output(T, @TypeOf(&s.items[1]), @TypeOf(env), @TypeOf(out));
            first.push(&s.items[0], input, env, Down{ .s = &s.items[1], .e = env, .out = out });
        }
    };
    return .init(.{ .state = Pair.State, .output = Pair.output, .push = Pair.push, .stopped = Pair.stopped, .parallel = Pair.first.implementation.parallel or Pair.rest.implementation.parallel });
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
