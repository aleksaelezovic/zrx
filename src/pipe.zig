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

    /// Declare push(ctx, step) and forward .end once. An optional initial
    /// value is local to a run. A type asks for its seed through DI.
    pub fn init(comptime config: anytype) Pipe {
        const Op = if (@TypeOf(config) == type) config else Callback(config);
        return .{ .implementation = if (@hasDecl(Op, "run")) Op else Operator(Op) };
    }

    /// A step receives only items. Return ?T to emit or skip, or void for a sink.
    pub fn step(comptime config: anytype) Pipe {
        const initial = if (@hasField(@TypeOf(config), "state")) config.state else {};
        const State = types.State(initial);
        const Adapter = struct {
            fn output(In: type, Env: type) type {
                types.assertHandled(In, types.parameter(config.step, 2));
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

    pub fn push(comptime self: Pipe, state: anytype, input: anytype, env: anytype, out: anytype) void {
        self.implementation.push(state, input, env, out);
    }

    pub fn stopped(comptime self: Pipe, state: anytype) bool {
        return self.implementation.stopped(state);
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
        if (comptime Env.has(*Cancellation)) if (env.get(*Cancellation).isCanceled()) return error.Canceled;

        var src: Source = undefined;
        try di.acquire(source, &src, &env);
        defer di.release(source, &src, &env);

        const up = SourceRun(Source){ .src = &src };
        try tasks.run(self.implementation, @as(*const Env, &env), &up);
        if (comptime Env.has(*Cancellation)) if (env.get(*Cancellation).isCanceled()) return error.Canceled;
    }
};

fn Operator(Op: type) type {
    const initial = if (@hasDecl(Op, "initial")) Op.initial else {};
    const State = types.State(initial);
    return struct {
        pub const parallel = false;

        pub fn Output(In: type, Env: type) type {
            if (@hasDecl(Op, "Output")) return Op.Output(In, Env);
            return In;
        }

        pub fn run(env: anytype, up: anytype, out: anytype) !void {
            const Input = Context(@TypeOf(up.*).Item, @TypeOf(env), @TypeOf(out), @TypeOf(out.demand));
            var input = Input{
                .state = if (@TypeOf(initial) == type) env.get(initial) else initial,
                .env = env,
                .down = out,
                .demand = out.demand,
            };
            return up.run(env, &input);
        }

        pub fn stopped(state: *const State) bool {
            return @hasDecl(Op, "stopped") and Op.stopped(state);
        }

        pub fn push(state: *State, input: anytype, env: anytype, out: anytype) void {
            if (@hasDecl(Op, "callback")) return Op.callback(state, input, env, out);
            const Input = Context(@TypeOf(input).Item, @TypeOf(env), @TypeOf(out), void);
            var ctx = Input{ .state = state.*, .env = env, .down = out, .demand = undefined };
            Op.push(&ctx, input);
            state.* = ctx.state;
        }

        fn Context(In: type, Env: type, Out: type, Demand: type) type {
            const T = Output(In, @typeInfo(Env).pointer.child);
            const Self = @This();
            return struct {
                state: State,
                env: Env,
                down: Out,
                demand: Demand,

                pub fn stopped(ctx: *@This()) bool {
                    return Self.stopped(&ctx.state) or ctx.down.stopped();
                }

                pub fn push(ctx: *@This(), step: Step(In)) void {
                    if (@TypeOf(ctx.demand) != void and step == .end) ctx.demand.stop();
                    if (!ctx.stopped()) Op.push(ctx, step);
                }

                pub fn emit(ctx: *@This(), step: Step(T)) void {
                    ctx.down.push(step);
                }
            };
        }
    };
}

// Adapt the original callback contract to the same operator context.
fn Callback(comptime config: anytype) type {
    const C = @TypeOf(config);
    return struct {
        pub const initial = if (@hasField(C, "state")) config.state else {};

        pub fn Output(In: type, Env: type) type {
            if (!@hasField(C, "output") or @TypeOf(config.output) == @TypeOf(null)) return In;
            if (@TypeOf(config.output) != type) return config.output(In, Env);
            if (config.output != In and types.fallible(In) and types.parameter(config.push, 3) != Step(In))
                types.assertHandled(In, null);
            return config.output;
        }

        pub fn push(ctx: anytype, step: anytype) void {
            callback(&ctx.state, step, ctx.env, ctx.down);
        }

        fn callback(state: anytype, step: anytype, env: anytype, down: anytype) void {
            const T = Output(@TypeOf(step).Item, @TypeOf(env.*));
            const result = env.invoke(.always_inline, config.push, .{ state, step, env, if (T == void) {} else down });
            if (@TypeOf(result) != void) @compileError("push must return void: emit a typed error item instead");
        }

        pub fn stopped(state: anytype) bool {
            return @hasField(C, "stopped") and @TypeOf(config.stopped) != @TypeOf(null) and config.stopped(state);
        }
    };
}

// Only the original source triggers execution. Each pipe above it has
// already initialized its own state and connected its output.
pub fn SourceRun(Source: type) type {
    return struct {
        pub const Item = Source.Item;
        src: *Source,

        pub fn run(up: @This(), env: anytype, receiver: anytype) !void {
            const Env = @TypeOf(env.*);
            const parallel = @TypeOf(receiver.demand) != void;
            const Driver = struct {
                down: @TypeOf(receiver),
                env: *const Env,
                ended: bool = false,

                fn canceled(o: *const @This()) bool {
                    if (parallel) o.env.get(std.Io).checkCancel() catch {
                        o.env.get(std.Io).recancel();
                        return true;
                    };
                    if (comptime Env.has(*Cancellation)) return o.env.get(*Cancellation).isCanceled();
                    return false;
                }
                pub fn stopped(o: *const @This()) bool {
                    return o.ended or o.canceled() or (parallel and o.down.demand.done.isSet());
                }
                pub inline fn push(o: *@This(), input: Step(Item)) void {
                    if (o.ended or o.canceled()) return;
                    if (parallel and input == .item and o.down.demand.done.isSet()) return;
                    o.down.push(input);
                    o.ended = input == .end or o.down.stopped();
                }
                pub fn wait(o: *@This(), io: std.Io) !void {
                    if (o.stopped()) return;
                    if (parallel) return o.down.demand.done.wait(io);
                    if (comptime Env.has(*Cancellation)) return o.env.get(*Cancellation).wait(io);
                    @compileError("a waiting source needs a worker or cancellation token");
                }
            };
            var driver = Driver{ .down = receiver, .env = env };
            if (comptime parallel or Env.has(*Cancellation)) if (driver.canceled()) return error.Canceled;
            driver.ended = driver.down.stopped();
            try sources.produce(up.src, env, &driver);
            if (comptime parallel or Env.has(*Cancellation)) if (driver.canceled()) return error.Canceled;
            driver.push(.end);
        }
    };
}

/// Each prefix is a push source for the next pipe. Only the last pipe sees
/// the outer destination, even when this whole pipe is used as a prefix.
pub fn pipe(comptime ops: anytype) Pipe {
    @setEvalBranchQuota(100_000);
    const children = comptime types.pipes(ops, .pipe);
    comptime var chain = children[0];
    inline for (children[1..]) |next| chain = connect(chain, next);
    chain.metadata = .{};
    return chain.withMetadata("name", "pipe");
}

fn connect(comptime first: Pipe, comptime next: Pipe) Pipe {
    const A = first.implementation;
    const B = next.implementation;
    const Pair = struct {
        pub const parallel = A.parallel or B.parallel;

        pub fn Output(In: type, Env: type) type {
            const T = A.Output(In, Env);
            if (T == void) {
                const name = first.metadata.get("name");
                const label: []const u8 = if (@typeInfo(@TypeOf(name)) == .pointer) name else "this pipe";
                @compileError("nothing can follow " ++ label ++ ": it is a sink");
            }
            return B.Output(T, Env);
        }

        pub fn run(env: anytype, up: anytype, out: anytype) !void {
            const Prefix = struct {
                pub const Item = A.Output(@TypeOf(up.*).Item, @TypeOf(env.*));
                source: @TypeOf(up),

                pub fn run(self: @This(), deps: anytype, down: anytype) !void {
                    return A.run(deps, self.source, down);
                }
            };
            return B.run(env, &Prefix{ .source = up }, out);
        }
    };
    // Keep the last operator's name for diagnostics while building the chain.
    return .{ .implementation = Pair, .metadata = next.metadata };
}

pub fn hasWorkers(comptime children: []const Pipe) bool {
    for (children) |child| if (child.implementation.parallel) return true;
    return false;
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
