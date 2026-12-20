//! A definition binds to Pipe(In, Out) once the upstream type is known.
//! Only the settings and the per-run state need runtime storage.
const std = @import("std");
const di = @import("di.zig");
const runtime = @import("scope.zig");

pub const Execution = enum { sync, queue, concurrent };
pub const Flow = enum { more, done };
pub const End = opaque {};
pub const Closed = struct {};
pub const Connection = @import("join.zig").Input;

pub const Metadata = struct {
    name: []const u8,
    execution: Execution = .sync,
    capacity: usize = 0,
    workers: usize = 1,
    /// Includes tasks started inside nested pipes.
    threaded: bool = false,
    /// A fold flushes a final value. A composite or worker owns completion.
    finish: enum { forward, flush, delegate } = .forward,
};

/// A pipe is a comptime value. Its concrete state lives in the run.
/// A named definition can be passed anywhere an inferred pipe can.
pub fn Pipe(In: type, Out: type) type {
    return struct {
        pub const Input = In;
        pub const Output = Out;
        meta: Metadata,
        State: type,
        Definition: type,

        pub fn init(comptime ops: anytype) @This() {
            @setEvalBranchQuota(100_000);
            const op = normalize(ops);
            const plan = bind(@TypeOf(op), In);
            if (@TypeOf(plan).Output != Out) @compileError("pipe output must be " ++ @typeName(Out));
            const config = if (@hasField(@TypeOf(op), "settings")) op.settings else op;
            const Fixed = struct {
                comptime settings: @TypeOf(config) = config,

                pub fn Stage(Item: type) type {
                    if (Item != In) @compileError("pipe input must be " ++ @typeName(In));
                    return plan.State;
                }
            };
            return .{ .meta = plan.meta, .State = plan.State, .Definition = Fixed };
        }
    };
}

/// All inferred definitions store just their settings. The compiler
/// specializes the state factory once the upstream type is known.
pub fn Define(Config: type, comptime factory: anytype, comptime options: anytype) type {
    return struct {
        pub const spec = options;
        settings: Config,

        pub fn Stage(In: type) type {
            return factory(In, Config, options);
        }
    };
}

pub fn bind(P: type, In: type) Pipe(In, P.Stage(In).Output) {
    const S = P.Stage(In);
    return .{ .meta = S.meta, .State = S, .Definition = P };
}

fn typed(T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "Input") and @hasDecl(T, "Output") and T == Pipe(T.Input, T.Output);
}

pub fn normalize(op: anytype) if (typed(@TypeOf(op))) op.Definition else Of(@TypeOf(op)) {
    if (comptime typed(@TypeOf(op))) return .{};
    return if (comptime @typeInfo(@TypeOf(op)).@"struct".is_tuple) pipe(op) else op;
}

fn Of(T: type) type {
    if (@typeInfo(T) == .@"struct") {
        if (@typeInfo(T).@"struct".is_tuple) return @TypeOf(pipe(@as(T, undefined)));
        if (@hasDecl(T, "Stage")) return T;
    }
    @compileError("expected a pipe or a tuple of pipes");
}

pub fn pipe(ops: anytype) Define(Children(@TypeOf(ops), normalize), Sequence, {}) {
    return .{ .settings = children(ops, normalize) };
}

// Defaults for a pipe that only needs push.
pub fn initState(state: anytype, op: anytype, env: anytype) void {
    if (@hasDecl(@TypeOf(state.*), "init")) {
        state.init(if (@hasField(@TypeOf(op), "settings")) op.settings else op, env);
    } else state.* = .{};
}

pub fn finishState(state: anytype, down: anytype) !void {
    const S = @TypeOf(state.*);
    if (S.meta.finish != .forward) try state.finish(down);
    if (S.meta.finish != .delegate) try end(down);
}

pub fn Jobs(S: type, Down: type) type {
    return if (S.meta.threaded) S.Tasks(Down) else @Tuple(&.{});
}

pub fn connect(state: anytype, down: anytype, demand: *runtime.Demand) Jobs(@TypeOf(state.*), @TypeOf(down)) {
    if (@TypeOf(state.*).meta.threaded) return state.tasks(down, demand);
    return .{};
}

// Preserve comptime fields when a tuple mixes named pipes and runtime settings.
pub fn Children(Tuple: type, comptime convert: anytype) type {
    if (@typeInfo(Tuple) != .@"struct" or !@typeInfo(Tuple).@"struct".is_tuple or di.types(Tuple).len == 0)
        @compileError("pipe expects a nonempty tuple of pipes");
    var list: [di.types(Tuple).len]type = undefined;
    for (&list, 0..) |*P, i| P.* = @TypeOf(convert(@as(Tuple, undefined)[i]));
    return @Tuple(&list);
}

pub fn children(ops: anytype, comptime convert: anytype) Children(@TypeOf(ops), convert) {
    var tuple: Children(@TypeOf(ops), convert) = undefined;
    inline for (ops, 0..) |op, i| tuple[i] = convert(op);
    return tuple;
}

fn Sequence(In: type, Ops: type, _: void) type {
    @setEvalBranchQuota(100_000);
    const stages = blk: {
        var list: [di.types(Ops).len]type = undefined;
        var T = In;
        for (di.types(Ops), &list) |Op, *S| {
            if (T == End) @compileError("nothing can follow a terminal pipe");
            S.* = bind(Op, T).State;
            T = S.*.Output;
        }
        break :blk list;
    };
    return struct {
        const Self = @This();
        pub const Output = stages[stages.len - 1].Output;
        pub const meta: Metadata = .{
            .name = "pipe",
            .finish = .delegate,
            .threaded = for (stages) |S| {
                if (S.meta.threaded) break true;
            } else false,
        };
        states: @Tuple(&stages),

        pub fn init(self: *Self, ops: Ops, env: anytype) void {
            inline for (&self.states, ops) |*state, def| initState(state, def, env);
        }

        // Each forward link knows its successor by type. Advancing
        // the link needs neither a runtime index nor a lookup.
        fn Forward(comptime i: usize, Tail: type) type {
            if (i == stages.len) return Tail;
            return struct {
                owner: *Self,
                tail: Tail,

                pub fn push(link: @This(), item: if (i == 0) In else stages[i - 1].Output) !Flow {
                    return link.owner.states[i].push(item, link.owner.at(i + 1, link.tail));
                }

                pub fn finish(link: @This()) !void {
                    try finishState(&link.owner.states[i], link.owner.at(i + 1, link.tail));
                }
            };
        }

        fn at(self: *Self, comptime i: usize, tail: anytype) Forward(i, @TypeOf(tail)) {
            return if (i == stages.len) tail else .{ .owner = self, .tail = tail };
        }

        pub fn push(self: *Self, item: In, tail: anytype) !Flow {
            return self.at(0, tail).push(item);
        }

        pub fn finish(self: *Self, tail: anytype) !void {
            return self.at(0, tail).finish();
        }

        pub fn Tasks(Tail: type) type {
            var jobs: []const type = &.{};
            for (stages, 0..) |S, i| {
                jobs = jobs ++ di.types(Jobs(S, Forward(i + 1, Tail)));
            }
            return @Tuple(jobs);
        }

        pub fn tasks(self: *Self, tail: anytype, demand: *runtime.Demand) Tasks(@TypeOf(tail)) {
            var jobs: Tasks(@TypeOf(tail)) = undefined;
            comptime var index = 0;
            inline for (&self.states, 0..) |*state, i| {
                inline for (connect(state, self.at(i + 1, tail), demand)) |job| {
                    jobs[index] = job;
                    index += 1;
                }
            }
            return jobs;
        }
    };
}

// An unconnected output has nothing to finish.
pub fn end(out: anytype) !void {
    if (@hasDecl(@TypeOf(out), "finish")) try out.finish();
}

pub fn program(source: anytype, ops: anytype) Program(@TypeOf(source), @TypeOf(normalize(ops))) {
    return .{ .source = source, .pipeline = normalize(ops) };
}

fn Program(Source: type, P: type) type {
    return struct {
        source: Source,
        pipeline: P,

        pub fn run(self: *const @This(), deps: anytype) !void {
            @setEvalBranchQuota(100_000);
            const Env = @TypeOf(deps);
            comptime di.check(Env);
            const plan = comptime bind(P, Source.Item);
            const Chain = plan.State;
            if (Chain.Output != End) @compileError("end the program with a sink");
            var chain: Chain = undefined;
            initState(&chain, self.pipeline, deps);
            const threaded = plan.meta.threaded;
            const Inlet = struct {
                state: *Chain,
                stop: if (threaded) runtime.Stop else void,

                pub fn push(in: @This(), item: Source.Item) !Flow {
                    // A retired path may never be selected again.
                    if (threaded and in.stop.requested()) return .done;
                    return in.state.push(item, Closed{});
                }
            };
            var demand: runtime.Demand = .{};
            const stop: runtime.Stop = .{ .event = &demand.event };
            const entry: Inlet = .{ .state = &chain, .stop = if (threaded) stop else {} };
            const env = if (comptime @hasDecl(Source, "stoppable") and Source.stoppable) deps ++ .{stop} else deps;
            if (!threaded) {
                try self.source.run(env, entry);
                return finishState(&chain, Closed{});
            }

            const io = di.get(deps, std.Io);
            const jobs = connect(&chain, Closed{}, &demand);
            const Feed = struct {
                source: *const Source,
                env: @TypeOf(env),
                out: Inlet,

                pub fn run(feed: @This(), scope: *runtime.Scope) !void {
                    try feed.source.run(feed.env, feed.out);
                    if (scope.active()) try finishState(feed.out.state, Closed{});
                }
            };
            const feed: Feed = .{ .source = &self.source, .env = env, .out = entry };
            var scope: runtime.Scope = .{ .io = io };
            // Start the consumers before the first push.
            try scope.run(jobs ++ .{feed});
        }
    };
}
