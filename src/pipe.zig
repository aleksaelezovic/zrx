//! A Pipe is a comptime declaration. Each run owns its state.
const std = @import("std");
const di = @import("di.zig");
const types = @import("utils.zig");
const sources = @import("source.zig");

pub const Flow = enum { more, done };

/// A missing item with .more skips, with .done it ends the stream.
/// A final item is delivered in the same push as its .done.
pub fn Step(T: type) type {
    return struct {
        pub const Item = T;
        item: ?T = null,
        flow: Flow = .more,
    };
}

pub const Pipe = struct {
    implementation: type,
    metadata: Metadata = .{},

    /// push(deps..., &state, input, env, out) can emit any number of steps.
    /// When the item type changes, supply .output as a type or fn(In, Env) type.
    /// Forward .done once, including when a pipe stops early.
    /// Set .remembers_stop only if later pushes return .done without side effects.
    pub fn init(comptime config: anytype) Pipe {
        return .{ .implementation = struct {
            pub const state = if (@hasField(@TypeOf(config), "state")) config.state else {};
            pub const output = if (@hasField(@TypeOf(config), "output")) config.output else null;
            pub const remembers_stop = @hasField(@TypeOf(config), "remembers_stop") and config.remembers_stop;
            const push = config.push;
            const narrow = if (@hasField(@TypeOf(config), "narrow")) config.narrow else null;
            const children = if (@hasField(@TypeOf(config), "children")) config.children else &[_]Pipe{};
        } };
    }

    /// step(deps..., &state, input, env) returns a Step. Only the adapter can emit.
    /// It carries input completion forward even when the handler skips.
    pub fn step(comptime config: anytype) Pipe {
        const initial = if (@hasField(@TypeOf(config), "state")) config.state else {};
        const State = di.Value(@TypeOf(initial));
        const Adapter = struct {
            fn output(In: type, Env: type) type {
                const Result = di.Output(config.step, &.{ *State, Step(In), *const Env });
                return Result.Item;
            }

            fn push(state: *State, input: anytype, env: anytype, out: anytype) !Flow {
                var result = env.call(config.step, .{ state, input, env });
                if (input.flow == .done) result.flow = .done;
                if (@TypeOf(result).Item != void and (result.item != null or result.flow == .done)) {
                    if (try out.push(result) == .done) return .done;
                }
                return result.flow;
            }
        };
        const narrow = if (@hasField(@TypeOf(config), "narrow")) config.narrow else null;
        return .init(.{ .state = initial, .output = Adapter.output, .push = Adapter.push, .narrow = narrow });
    }

    pub fn withMetadata(comptime self: Pipe, comptime key: []const u8, comptime value: anytype) Pipe {
        return .{ .implementation = self.implementation, .metadata = self.metadata.put(key, value) };
    }

    pub fn push(comptime self: Pipe, state: anytype, input: anytype, env: anytype, out: anytype) !Flow {
        if (input.item == null and input.flow == .more) return .more;
        return env.call(self.implementation.push, .{ state, input, env, out });
    }

    pub fn run(comptime self: Pipe, source: anytype, deps: anytype) !void {
        @setEvalBranchQuota(100_000);
        const Source = di.Value(@TypeOf(source));
        comptime types.assertRun(self, Source, @TypeOf(deps));
        const Env = di.Env(@TypeOf(deps));
        const children = self.implementation.children;
        if (comptime children.len > 1 and @TypeOf(source) == sources.Slice(Source.Item) and !Env.has(*Cancellation)) {
            const narrow = children[0].implementation.narrow;
            if (comptime @TypeOf(narrow) != @TypeOf(null))
                return chain(children[1..]).run(Source{ .items = narrow(source.items) }, deps);
        }
        const order = di.orderOf(deps);
        const initial = self.implementation.state;
        const Run = struct { env: Env, state: di.Value(@TypeOf(initial)) };
        var run_state: Run = undefined;
        const env = &run_state.env;
        try di.acquireAll(deps, &env.deps, env, &order);
        defer di.releaseAll(deps, &env.deps, env, &order);

        if (comptime Env.has(*Cancellation)) {
            if (env.get(*Cancellation).isCanceled()) return error.Canceled;
        }

        var src: Source = undefined;
        try di.acquire(source, &src, env);
        defer di.release(source, &src, env);

        try di.acquire(initial, &run_state.state, env);
        defer di.release(initial, &run_state.state, env);

        const Out = struct {
            context: *Run,
            stopped: bool = false,

            pub fn push(out: *@This(), input: Step(Source.Item)) !Flow {
                return out.send(input, false);
            }

            fn send(out: *@This(), input: Step(Source.Item), comptime end: bool) !Flow {
                if (out.stopped) return .done;
                if (comptime Env.has(*Cancellation)) {
                    if (out.context.env.get(*Cancellation).isCanceled()) return error.Canceled;
                }
                // Specialize the chain for the automatic end so the item loop has one call site.
                const End = struct {};
                const tail = if (end and children.len != 0) End{} else {};
                const flow = try self.push(&out.context.state, input, @as(*const Env, &out.context.env), tail);
                out.stopped = flow == .done or input.flow == .done;
                return if (out.stopped) .done else .more;
            }
        };
        var out = Out{ .context = &run_state };
        if (Source == sources.Producer(Source.Item, Source.run)) {
            try env.call(Source.run, .{&out});
        } else {
            const params = @typeInfo(@TypeOf(Source.run)).@"fn".param_types;
            if (params.len < 2) @compileError("source run expects self and out after any dependencies");
            const receiver = if (params[params.len - 2] == Source) src else &src;
            try env.call(Source.run, .{ receiver, &out });
        }
        if (!out.stopped) _ = try out.send(.{ .flow = .done }, true);
        if (comptime Env.has(*Cancellation)) {
            if (env.get(*Cancellation).isCanceled()) return error.Canceled;
        }
    }
};

pub fn pipe(comptime ops: anytype) Pipe {
    @setEvalBranchQuota(100_000);
    const children = comptime types.pipes(ops, .pipe);
    return chain(&children);
}

fn chain(comptime children: []const Pipe) Pipe {
    const Chain = struct {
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

        fn push(states: anytype, input: anytype, env: anytype, out: anytype) !Flow {
            return at(0, states, input, env, out);
        }

        fn at(comptime i: usize, states: anytype, input: anytype, env: anytype, out: anytype) !Flow {
            if (i == children.len) return out.push(input);
            const T = types.output(children[i], @TypeOf(input).Item, @TypeOf(env.*));
            const Next = struct {
                states: @TypeOf(states),
                env: @TypeOf(env),
                out: @TypeOf(out),

                pub fn push(next: @This(), value: Step(T)) !Flow {
                    return at(i + 1, next.states, value, next.env, next.out);
                }
            };
            return children[i].push(&states[i], input, env, Next{ .states = states, .env = env, .out = out });
        }
    };
    const p: Pipe = .init(.{
        .state = types.states(children),
        .children = children,
        .remembers_stop = children[0].implementation.remembers_stop,
        .output = Chain.output,
        .push = Chain.push,
    });
    return p.withMetadata("name", "pipe");
}

/// Optional cooperative cancellation. A token supplied to run belongs to
/// the caller and may be shared across runs. Only the caller cancels it.
pub const Cancellation = struct {
    event: std.Io.Event = .unset,
    aborted: std.atomic.Value(bool) = .init(false),

    // A normal stop wakes only the producer with this private token.
    fn stop(self: *Cancellation, io: std.Io) void {
        self.event.set(io);
    }

    pub fn cancel(self: *Cancellation, io: std.Io) void {
        self.aborted.store(true, .release);
        self.stop(io);
    }

    pub fn isCanceled(self: *const Cancellation) bool {
        return self.aborted.load(.acquire);
    }

    /// A graceful stop returns normally. Cancellation returns error.Canceled.
    pub fn wait(self: *Cancellation, io: std.Io) std.Io.Cancelable!void {
        try self.event.wait(io);
        if (self.isCanceled()) return error.Canceled;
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
