//! A Pipe is a comptime declaration. Each run owns its state.
const std = @import("std");
const di = @import("di.zig");
const types = @import("utils.zig");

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

    /// push(&state, input, env, out) can emit any number of steps.
    /// When the item type changes, supply .output as a type or fn(In, Env) type.
    /// Forward .done once, including when a pipe stops early.
    pub fn init(comptime config: anytype) Pipe {
        return .{ .implementation = struct {
            pub const state = if (@hasField(@TypeOf(config), "state")) config.state else {};
            pub const output = if (@hasField(@TypeOf(config), "output")) config.output else null;
            const push = config.push;
        } };
    }

    /// step(&state, input, env) returns a Step. Only the adapter can emit.
    /// It carries input completion forward even when the handler skips.
    pub fn step(comptime config: anytype) Pipe {
        const initial = if (@hasField(@TypeOf(config), "state")) config.state else {};
        const State = di.Value(@TypeOf(initial));
        const Adapter = struct {
            fn output(In: type, Env: type) type {
                const Result = @TypeOf(config.step(@as(*State, undefined), @as(Step(In), undefined), @as(*const Env, undefined)));
                return Result.Item;
            }

            fn push(state: *State, input: anytype, env: anytype, out: anytype) !Flow {
                var result = config.step(state, input, env);
                if (input.flow == .done) result.flow = .done;
                if (@TypeOf(result).Item != void and (result.item != null or result.flow == .done)) {
                    if (try out.push(result) == .done) return .done;
                }
                return result.flow;
            }
        };
        return .init(.{ .state = initial, .output = Adapter.output, .push = Adapter.push });
    }

    pub fn withMetadata(comptime self: Pipe, comptime key: []const u8, comptime value: anytype) Pipe {
        return .{ .implementation = self.implementation, .metadata = self.metadata.put(key, value) };
    }

    pub fn push(comptime self: Pipe, state: anytype, input: anytype, env: anytype, out: anytype) !Flow {
        if (input.item == null and input.flow == .more) return .more;
        return self.implementation.push(state, input, env, out);
    }

    pub fn run(comptime self: Pipe, source: anytype, deps: anytype) !void {
        @setEvalBranchQuota(100_000);
        const Source = di.Value(@TypeOf(source));
        comptime types.assertRun(self, Source, @TypeOf(deps));
        const Env = di.Env(@TypeOf(deps));
        const order = di.orderOf(deps);
        var env: Env = undefined;
        try di.acquireAll(deps, &env.deps, &env, &order);
        defer di.releaseAll(deps, &env.deps, &env, &order);

        if (comptime Env.has(*Cancellation)) {
            if (env.get(*Cancellation).isCanceled()) return error.Canceled;
        }

        var src: Source = undefined;
        try di.acquire(source, &src, &env);
        defer di.release(source, &src, &env);

        const initial = self.implementation.state;
        var state: di.Value(@TypeOf(initial)) = undefined;
        try di.acquire(initial, &state, &env);
        defer di.release(initial, &state, &env);

        const Out = struct {
            state: *@TypeOf(state),
            env: *const Env,
            stopped: bool = false,

            pub fn push(out: *@This(), input: Step(Source.Item)) !Flow {
                if (out.stopped) return .done;
                if (comptime Env.has(*Cancellation)) {
                    if (out.env.get(*Cancellation).isCanceled()) return error.Canceled;
                }
                const flow = try self.push(out.state, input, out.env, {});
                out.stopped = flow == .done or input.flow == .done;
                return if (out.stopped) .done else .more;
            }
        };
        var out = Out{ .state = &state, .env = &env };
        try src.run(&out);
        if (!out.stopped) _ = try out.push(.{ .flow = .done });
    }
};

pub fn pipe(comptime ops: anytype) Pipe {
    @setEvalBranchQuota(100_000);
    const children = comptime types.pipes(ops, .pipe);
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
    const p: Pipe = .init(.{ .state = types.states(&children), .output = Chain.output, .push = Chain.push });
    return p.withMetadata("name", "pipe");
}

/// Optional, caller-owned cooperative cancellation. Waiting sources may
/// block on the same event. No Io is needed to construct or poll it.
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
