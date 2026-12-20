//! Every pipe specializes to a stage with an input, an output and push.
//! Connections and optional lifecycle hooks are resolved at compile time.
const std = @import("std");
const di = @import("di.zig");
const runtime = @import("scope.zig");

pub const Execution = enum { sync, queue, concurrent };
pub const Flow = enum { more, done };
pub const End = opaque {};
pub const Closed = struct {};
pub const Connection = @import("join.zig").Input;

/// A definition supplies Stage(Env, In). Tuples are shorthand for a sequence.
pub fn Of(T: type) type {
    if (@typeInfo(T) == .@"struct") {
        if (@typeInfo(T).@"struct".is_tuple) return Sequence(T);
        if (@hasDecl(T, "Stage")) return T;
    }
    @compileError("expected a pipe or a tuple of pipes");
}

pub fn normalize(ops: anytype) Of(@TypeOf(ops)) {
    return if (comptime @TypeOf(ops) == Of(@TypeOf(ops))) ops else pipe(ops);
}

pub fn pipe(ops: anytype) Sequence(@TypeOf(ops)) {
    var result: Sequence(@TypeOf(ops)) = undefined;
    inline for (ops, 0..) |op, i| result.ops[i] = normalize(op);
    return result;
}

// Defaults for a pipe that only needs push.
pub fn initState(state: anytype, op: anytype, env: anytype) void {
    if (@hasDecl(@TypeOf(state.*), "init")) state.init(op, env) else state.* = .{};
}

pub fn finishState(state: anytype, down: anytype) !void {
    const S = @TypeOf(state.*);
    if (@hasDecl(S, "finish")) try state.finish(down);
    if (!@hasDecl(S, "owns_tail")) try end(down);
}

pub fn Jobs(S: type, Down: type) type {
    return if (@hasDecl(S, "Tasks")) S.Tasks(Down) else @Tuple(&.{});
}

pub fn connect(state: anytype, down: anytype, demand: *runtime.Demand) Jobs(@TypeOf(state.*), @TypeOf(down)) {
    if (@hasDecl(@TypeOf(state.*), "tasks")) return state.tasks(down, demand);
    return .{};
}

fn Sequence(Tuple: type) type {
    if (@typeInfo(Tuple) != .@"struct" or !@typeInfo(Tuple).@"struct".is_tuple or di.types(Tuple).len == 0)
        @compileError("pipe expects a nonempty tuple of pipes");
    const Ops = blk: {
        var list: [di.types(Tuple).len]type = undefined;
        for (di.types(Tuple), &list) |T, *P| P.* = Of(T);
        break :blk @Tuple(&list);
    };
    return struct {
        pub const execution: Execution = .sync;
        pub const name = "pipe";
        ops: Ops,

        pub fn Stage(Env: type, In: type) type {
            @setEvalBranchQuota(100_000);
            const stages = blk: {
                var list: [di.types(Ops).len]type = undefined;
                var T = In;
                for (di.types(Ops), &list) |Op, *S| {
                    if (T == End) @compileError("nothing can follow a terminal pipe");
                    S.* = Op.Stage(Env, T);
                    T = S.*.Output;
                }
                break :blk list;
            };
            return struct {
                const Self = @This();
                pub const Input = In;
                pub const Output = stages[stages.len - 1].Output;
                pub const owns_tail = true;
                states: @Tuple(&stages),

                pub fn init(self: *Self, op: *const Sequence(Tuple), env: Env) void {
                    inline for (&self.states, &op.ops) |*state, *def| initState(state, def, env);
                }

                // Each forward link knows its successor by type. Advancing
                // the link needs neither a runtime index nor a lookup.
                fn Forward(comptime i: usize, Tail: type) type {
                    if (i == stages.len) return Tail;
                    const Next = Forward(i + 1, Tail);
                    return struct {
                        owner: *Self,
                        tail: Tail,

                        fn next(link: @This()) Next {
                            return if (i + 1 == stages.len) link.tail else .{ .owner = link.owner, .tail = link.tail };
                        }

                        pub fn push(link: @This(), item: if (i == 0) In else stages[i - 1].Output) !Flow {
                            return link.owner.states[i].push(item, link.next());
                        }

                        pub fn finish(link: @This()) !void {
                            try finishState(&link.owner.states[i], link.next());
                        }
                    };
                }

                fn entry(self: *Self, tail: anytype) Forward(0, @TypeOf(tail)) {
                    return .{ .owner = self, .tail = tail };
                }

                pub fn push(self: *Self, item: In, tail: anytype) !Flow {
                    return self.entry(tail).push(item);
                }

                pub fn finish(self: *Self, tail: anytype) !void {
                    return self.entry(tail).finish();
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
                    comptime var at = 0;
                    inline for (&self.states, 0..) |*state, i| {
                        const link: Forward(i, @TypeOf(tail)) = .{ .owner = self, .tail = tail };
                        inline for (connect(state, link.next(), demand)) |job| {
                            jobs[at] = job;
                            at += 1;
                        }
                    }
                    return jobs;
                }
            };
        }
    };
}

// An unconnected output has nothing to finish.
pub fn end(out: anytype) !void {
    if (@hasDecl(@TypeOf(out), "finish")) try out.finish();
}

pub fn program(source: anytype, ops: anytype) Program(@TypeOf(source), Of(@TypeOf(ops))) {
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
            const Chain = P.Stage(Env, Source.Item);
            if (Chain.Output != End) @compileError("end the program with a sink");
            var chain: Chain = undefined;
            initState(&chain, &self.pipeline, deps);
            const threaded = comptime di.types(Jobs(Chain, Closed)).len != 0;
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
            const children = connect(&chain, Closed{}, &demand);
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
            try scope.run(children ++ .{feed});
        }
    };
}
