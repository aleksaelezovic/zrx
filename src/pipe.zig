//! A pipe is itself an operator. Its input and environment specialize
//! the tuple once. Only state lives in the instance.
const std = @import("std");
const di = @import("di.zig");
const runtime = @import("scope.zig");

pub const Execution = enum { sync, queue, concurrent };
pub const Flow = enum { more, done };
pub const End = opaque {};
pub const Closed = struct {};

pub fn pipe(ops: anytype) Pipe(@TypeOf(ops)) {
    return .{ .ops = ops };
}

pub fn Of(T: type) type {
    if (@typeInfo(T) == .@"struct" and @hasDecl(T, "execution") and @TypeOf(T.execution) == Execution) return T;
    return Pipe(T);
}

pub fn normalize(ops: anytype) Of(@TypeOf(ops)) {
    return if (comptime @TypeOf(ops) == Of(@TypeOf(ops))) ops else pipe(ops);
}

fn Pipe(Ops: type) type {
    if (@typeInfo(Ops) != .@"struct" or !@typeInfo(Ops).@"struct".is_tuple or di.types(Ops).len == 0)
        @compileError("pipe expects a nonempty tuple of operators");
    return struct {
        pub const execution: Execution = .sync;
        pub const name = "pipe";
        ops: @Tuple(di.types(Ops)),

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

                pub fn init(self: *Self, op: *const Pipe(Ops), env: Env) void {
                    inline for (stages, 0..) |S, i| {
                        if (@hasDecl(S, "init")) self.states[i].init(&op.ops[i], env) else self.states[i] = .{};
                    }
                }

                // Each forward link knows its successor by type. Advancing
                // the link needs neither a runtime index nor a lookup.
                fn Forward(comptime i: usize, Tail: type) type {
                    if (i == stages.len) return Tail;
                    const Next = Forward(i + 1, Tail);
                    const S = stages[i];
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
                            if (@hasDecl(S, "finish")) try link.owner.states[i].finish(link.next());
                            if (!@hasDecl(S, "owns_tail")) try end(link.next());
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
                        if (@hasDecl(S, "Tasks")) jobs = jobs ++ di.types(S.Tasks(Forward(i + 1, Tail)));
                    }
                    return @Tuple(jobs);
                }

                pub fn tasks(self: *Self, tail: anytype, demand: *runtime.Demand) Tasks(@TypeOf(tail)) {
                    var jobs: Tasks(@TypeOf(tail)) = undefined;
                    comptime var at = 0;
                    inline for (stages, 0..) |S, i| {
                        if (!@hasDecl(S, "Tasks")) continue;
                        const link: Forward(i, @TypeOf(tail)) = .{ .owner = self, .tail = tail };
                        inline for (self.states[i].tasks(link.next(), demand)) |job| {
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

// A shared join has push only. The last producer's owner ends the tail.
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
            chain.init(&self.pipeline, deps);
            const Inlet = struct {
                state: *Chain,

                pub fn push(in: @This(), item: Source.Item) !Flow {
                    return in.state.push(item, Closed{});
                }
            };
            const entry: Inlet = .{ .state = &chain };
            var demand: runtime.Demand = .{};
            const env = if (comptime @hasDecl(Source, "stoppable") and Source.stoppable)
                deps ++ .{runtime.Stop{ .event = &demand.event }}
            else
                deps;
            if (comptime di.types(Chain.Tasks(Closed)).len == 0) {
                try self.source.run(env, entry);
                return chain.finish(Closed{});
            }

            const io = di.get(deps, std.Io);
            const children = chain.tasks(Closed{}, &demand);
            const Feed = struct {
                source: *const Source,
                env: @TypeOf(env),
                out: Inlet,

                pub fn run(feed: @This(), scope: *runtime.Scope) !void {
                    try feed.source.run(feed.env, feed.out);
                    if (scope.active()) try feed.out.state.finish(Closed{});
                }
            };
            const feed: Feed = .{ .source = &self.source, .env = env, .out = entry };
            var scope: runtime.Scope = .{ .io = io };
            // Start the consumers before the first push.
            try scope.run(children ++ .{feed});
        }
    };
}
