//! The pipe contract and the building blocks used by ops.zig.
const std = @import("std");
const composition = @import("core/pipe.zig");
const linear = @import("core/transform.zig");
const workers = @import("core/worker.zig");
const sources = @import("core/source.zig");
const di = @import("core/di.zig");

pub const pipe = composition.pipe;
pub const transform = linear.transform;
pub const fork = @import("core/fork.zig").fork;
pub const worker = workers.worker;

pub const Emit = linear.Emit;
pub const Many = linear.Many;
pub const normalize = composition.normalize;
pub const check = @import("core/check.zig");
pub const HandlerOutput = di.Output;
pub const initialValue = di.initialValue;

pub const Resource = di.Resource;
pub const resource = di.resource;
pub const fromSlice = sources.fromSlice;
pub const fromProducer = sources.fromProducer;
pub const Cancellation = sources.Cancellation;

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
        return if (@hasDecl(Op, "run")) .{ .implementation = Op } else linear.custom(Op);
    }

    /// A step receives only items. Return ?T to emit or skip, or void for a sink.
    pub fn step(comptime config: anytype) Pipe {
        const seed = if (@hasField(@TypeOf(config), "state")) config.state else {};
        const State = di.State(seed);
        return linear.transform(struct {
            value: State,

            pub fn init(env: anytype) @This() {
                return .{ .value = di.initialValue(State, env, seed) };
            }

            fn Result(In: type, Env: type) type {
                check.assertHandled(In, check.parameter(config.step, 2));
                const R = di.Output(config.step, &.{ *State, In, Env });
                if (R == void) return void;
                if (@typeInfo(R) != .optional) @compileError("step expects ?T or void");
                const T = @typeInfo(R).optional.child;
                if (T == void) @compileError("a step sink must return void");
                return linear.Emit(T);
            }

            pub fn apply(self: *@This(), env: anytype, item: anytype) Result(@TypeOf(item), @TypeOf(env)) {
                const result = env.invoke(.always_inline, config.step, .{ &self.value, item, env });
                if (@TypeOf(result) == void) return;
                return if (result) |v| .{ .one = v } else .skip;
            }
        });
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
        comptime assertRun(self, Source, @TypeOf(deps));
        const Env = di.Env(@TypeOf(deps));
        const order = di.orderOf(deps);
        var env: Env = undefined;
        try di.acquireAll(deps, &env.deps, &env, &order);
        defer di.releaseAll(deps, &env.deps, &env, &order);
        if (comptime Env.has(*Cancellation)) if (env.get(*Cancellation).isCanceled()) return error.Canceled;

        var src: Source = undefined;
        try di.acquire(source, &src, &env);
        defer di.release(source, &src, &env);

        const up = sources.SourceRun(Source){ .src = &src };
        try workers.run(self.implementation, @as(*const Env, &env), &up);
        if (comptime Env.has(*Cancellation)) if (env.get(*Cancellation).isCanceled()) return error.Canceled;
    }
};

// Adapt the original callback contract to the same operator context.
fn Callback(comptime config: anytype) type {
    const C = @TypeOf(config);
    return struct {
        pub const initial = if (@hasField(C, "state")) config.state else {};

        pub fn Output(In: type, Env: type) type {
            if (!@hasField(C, "output") or @TypeOf(config.output) == @TypeOf(null)) return In;
            if (@TypeOf(config.output) != type) return config.output(In, Env);
            if (config.output != In and check.fallible(In) and check.parameter(config.push, 3) != Step(In))
                check.assertHandled(In, null);
            return config.output;
        }

        pub fn push(ctx: anytype, step: anytype) void {
            callback(&ctx.state, step, ctx.env, ctx.down);
        }

        pub fn callback(state: anytype, step: anytype, env: anytype, down: anytype) void {
            const T = Output(@TypeOf(step).Item, @TypeOf(env.*));
            const result = env.invoke(.always_inline, config.push, .{ state, step, env, if (T == void) {} else down });
            if (@TypeOf(result) != void) @compileError("push must return void: emit a typed error item instead");
        }

        pub fn stopped(state: anytype) bool {
            return @hasField(C, "stopped") and @TypeOf(config.stopped) != @TypeOf(null) and config.stopped(state);
        }
    };
}

fn assertRun(comptime p: Pipe, Source: type, Deps: type) void {
    if (@typeInfo(Source) != .@"struct" or !@hasDecl(Source, "Item") or !@hasDecl(Source, "run"))
        @compileError("run expects a source first, such as fromSlice(items), found " ++ @typeName(Source));
    if (!composition.isTuple(Deps)) @compileError("run expects a tuple of dependencies, found " ++ @typeName(Deps));
    const T = p.implementation.Output(Source.Item, di.Env(Deps));
    check.assertHandled(T, null);
    if (T != void) @compileError("run needs a pipe that ends in a sink, and this one emits " ++ @typeName(T) ++ ": end it with forEach(handler) or drain()");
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
