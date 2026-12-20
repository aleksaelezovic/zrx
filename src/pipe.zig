//! One compile-time description for every pipe. Settings are ordinary
//! values. Each run creates fresh state for each occurrence.
const std = @import("std");
const di = @import("di.zig");
const runtime = @import("scope.zig");

pub const Flow = enum { more, done };
pub const End = opaque {};
pub const Closed = struct {
    pub fn finish(_: Closed) !void {}
};
pub const Connection = @import("join.zig").Input;

pub const Pipe = struct {
    name: []const u8,
    Output: type,
    State: type,
    threaded: bool = false,

    pub fn step(comptime name: []const u8, Out: type, State: type) Pipe {
        return .{ .name = name, .Output = Out, .State = State };
    }

    // A step returns at most one item. Pipes such as flatten drive
    // the downstream input directly and can push any number of items.
    pub fn push(comptime p: Pipe, state: *p.State, item: anytype, down: anytype) !Flow {
        if (@hasDecl(p.State, "push")) return state.push(item, down);
        const next = try state.step(item);
        if (p.Output != End) {
            if (next.output) |value| if (try down.push(value) == .done) return .done;
        }
        return next.flow;
    }

    pub fn bind(P: type, In: type) Pipe {
        if (@typeInfo(P) == .@"struct") {
            if (@typeInfo(P).@"struct".is_tuple) return sequence(In, P, {});
            if (@hasDecl(P, "bind")) return P.bind(In);
            if (@hasDecl(P, "Stage")) {
                const S = P.Stage(In);
                return step(P.name, S.Output, S);
            }
        }
        @compileError("expected a pipe or a tuple of pipes");
    }

    pub fn sequence(In: type, Ops: type, _: void) Pipe {
        if (@typeInfo(Ops) != .@"struct" or !@typeInfo(Ops).@"struct".is_tuple or di.types(Ops).len == 0)
            @compileError("pipe expects a nonempty tuple of pipes");
        var pipes: [di.types(Ops).len]Pipe = undefined;
        var T = In;
        for (di.types(Ops), &pipes) |Op, *p| {
            if (T == End) @compileError("nothing can follow a terminal pipe");
            p.* = bind(Op, T);
            T = p.Output;
        }
        return .{ .name = "pipe", .Output = T, .State = Chain(In, Ops, pipes), .threaded = anyThreaded(&pipes) };
    }

    pub fn anyThreaded(pipes: []const Pipe) bool {
        for (pipes) |p| if (p.threaded) return true;
        return false;
    }

    pub fn States(pipes: []const Pipe) type {
        var list: [pipes.len]type = undefined;
        for (pipes, &list) |p, *S| S.* = p.State;
        return @Tuple(&list);
    }

    pub fn Jobs(comptime p: Pipe, Down: type) type {
        return if (p.threaded) p.State.Tasks(Down) else @Tuple(&.{});
    }

    pub fn connect(comptime p: Pipe, state: *p.State, down: anytype, demand: *runtime.Demand) p.Jobs(@TypeOf(down)) {
        if (p.threaded) return state.tasks(down, demand);
        return .{};
    }

    fn run(comptime p: Pipe, op: anytype, source: anytype, deps: anytype) !void {
        if (p.Output != End) @compileError("end the pipe with a sink");
        comptime di.check(@TypeOf(deps));
        const Source = @TypeOf(source.*);
        var state: p.State = undefined;
        initState(&state, op, deps);
        var demand: runtime.Demand = .{};
        const stop: runtime.Stop = .{ .event = &demand.event };
        const env = if (comptime @hasDecl(Source, "stoppable") and Source.stoppable) deps ++ .{stop} else deps;
        const Feed = struct {
            source: *const Source,
            env: @TypeOf(env),
            state: *p.State,
            stop: if (p.threaded) runtime.Stop else void,

            pub fn push(self: *const @This(), item: Source.Item) !Flow {
                if (p.threaded and self.stop.requested()) return .done;
                return p.push(self.state, item, Closed{});
            }

            pub fn run(self: @This(), scope: *runtime.Scope) !void {
                try self.source.run(self.env, &self);
                if (scope.active()) try finishState(self.state, Closed{});
            }
        };
        const feed: Feed = .{ .source = source, .env = env, .state = &state, .stop = if (p.threaded) stop else {} };
        if (!p.threaded) {
            try source.run(env, &feed);
            return finishState(&state, Closed{});
        }
        var scope: runtime.Scope = .{ .io = di.get(deps, std.Io) };
        try scope.run(p.connect(&state, Closed{}, &demand) ++ .{feed});
    }
};

/// The input comes from the source or the previous pipe. Only the
/// settings need storage before then.
pub fn Define(Config: type, comptime factory: anytype, comptime options: anytype) type {
    return struct {
        settings: Config,

        pub fn bind(In: type) Pipe {
            return factory(In, Config, options);
        }

        pub fn run(self: *const @This(), source: anytype, deps: anytype) !void {
            @setEvalBranchQuota(100_000);
            const p = comptime bind(@TypeOf(source).Item);
            return p.run(self.*, &source, deps);
        }
    };
}

pub fn pipe(ops: anytype) Define(@TypeOf(ops), Pipe.sequence, {}) {
    return .{ .settings = ops };
}

pub fn initState(state: anytype, op: anytype, env: anytype) void {
    if (@hasDecl(@TypeOf(state.*), "init")) {
        state.init(if (@hasField(@TypeOf(op), "settings")) op.settings else op, env);
    } else state.* = .{};
}

pub fn finishState(state: anytype, down: anytype) !void {
    if (@hasDecl(@TypeOf(state.*), "finish")) return state.finish(down);
    return down.finish();
}

fn Chain(In: type, Ops: type, comptime pipes: [di.types(Ops).len]Pipe) type {
    return struct {
        const Self = @This();
        states: Pipe.States(&pipes),

        pub fn init(self: *Self, ops: Ops, env: anytype) void {
            inline for (&self.states, ops) |*state, def| initState(state, def, env);
        }

        // Each forward link knows its successor by type. Advancing
        // the link needs neither a runtime index nor a lookup.
        fn Forward(comptime i: usize, Tail: type) type {
            if (i == pipes.len) return Tail;
            return struct {
                owner: *Self,
                tail: Tail,

                pub fn push(link: @This(), item: if (i == 0) In else pipes[i - 1].Output) !Flow {
                    return pipes[i].push(&link.owner.states[i], item, link.owner.at(i + 1, link.tail));
                }

                pub fn finish(link: @This()) !void {
                    try finishState(&link.owner.states[i], link.owner.at(i + 1, link.tail));
                }
            };
        }

        fn at(self: *Self, comptime i: usize, tail: anytype) Forward(i, @TypeOf(tail)) {
            return if (i == pipes.len) tail else .{ .owner = self, .tail = tail };
        }

        pub fn push(self: *Self, item: In, tail: anytype) !Flow {
            return self.at(0, tail).push(item);
        }

        pub fn finish(self: *Self, tail: anytype) !void {
            return self.at(0, tail).finish();
        }

        pub fn Tasks(Tail: type) type {
            var jobs: []const type = &.{};
            for (pipes, 0..) |p, i| {
                jobs = jobs ++ di.types(p.Jobs(Forward(i + 1, Tail)));
            }
            return @Tuple(jobs);
        }

        pub fn tasks(self: *Self, tail: anytype, demand: *runtime.Demand) Tasks(@TypeOf(tail)) {
            var jobs: Tasks(@TypeOf(tail)) = undefined;
            comptime var index = 0;
            inline for (&self.states, 0..) |*state, i| {
                inline for (pipes[i].connect(state, self.at(i + 1, tail), demand)) |job| {
                    jobs[index] = job;
                    index += 1;
                }
            }
            return jobs;
        }
    };
}
