//! Every operator is a `Pipe`: a value that holds its settings. What it
//! emits and what state it needs are known once it is told its input, and
//! that description is its `Meta`. A tuple of pipes is a pipe. A pipe that
//! ends in a sink can run.
const std = @import("std");
const di = @import("di.zig");
const scope = @import("scope.zig");

/// What a push answers: whether its sender should send more.
pub const Flow = enum { more, done };

/// The output of a sink.
pub const End = opaque {};

/// What follows a sink: nothing to push to, nothing to finish.
pub const Closed = struct {
    pub fn finish(_: Closed) !void {}
};

/// Told apart by a type nobody else can name: a pipe is what `Pipe` made.
const Mark = opaque {};

/// What a pipe is once its input type is known.
///
/// `State` is constructed in place for each run and each occurrence:
///
///     init(self, settings, env) void         optional, else `.{}`
///     push(self, item, down) !Flow           one input, any number of `down.push`
///     finish(self, down) !void               optional, else `down.finish()`
///
/// `finish` means the input has ended. A state that declares it passes the
/// end on with `down.finish()` once it has pushed what it still owes, or
/// hands that to a task of its own.
pub const Meta = struct {
    name: []const u8,
    Output: type,
    State: type,
    /// The state starts tasks: it also has `Tasks(Down)` and
    /// `tasks(self, down, demand)`.
    spawns: bool = false,

    /// The description of a pipe, or of a tuple of pipes, put to `In`.
    pub fn of(P: type, In: type) Meta {
        if (di.isTuple(P)) return sequence(In, P, {});
        if (isPipe(P)) return P.meta(In);
        @compileError("expected a pipe or a tuple of pipes, found " ++ @typeName(P));
    }
};

// What a pipe that holds other pipes asks of them. A pipe that starts no
// task has none to give.

pub fn anySpawns(metas: []const Meta) bool {
    for (metas) |m| if (m.spawns) return true;
    return false;
}

pub fn States(metas: []const Meta) type {
    var list: [metas.len]type = undefined;
    for (metas, &list) |m, *S| S.* = m.State;
    return @Tuple(&list);
}

pub fn taskTypes(comptime m: Meta, Down: type) type {
    return if (m.spawns) m.State.Tasks(Down) else @Tuple(&.{});
}

pub fn tasksOf(comptime m: Meta, state: *m.State, down: anytype, demand: *scope.Demand) taskTypes(m, @TypeOf(down)) {
    if (m.spawns) return state.tasks(down, demand);
    return .{};
}

pub fn isPipe(P: type) bool {
    return @typeInfo(P) == .@"struct" and @hasDecl(P, "zrx_pipe") and @TypeOf(P.zrx_pipe) == type and P.zrx_pipe == Mark;
}

/// The one type of every pipe. An operator is a function that returns one:
///
///     pub fn take(n: usize) Pipe(usize, Take, {}) {
///         return .{ .settings = n };
///     }
///     fn Take(In: type, Settings: type, comptime options: void) Meta { ... }
///
/// `settings` is what the pipe is given when it is written, a value like
/// any other. `describe` is asked once the input type is known.
pub fn Pipe(Settings: type, comptime describe: anytype, comptime options: anytype) type {
    return struct {
        settings: Settings,

        pub const zrx_pipe = Mark;

        pub fn meta(In: type) Meta {
            return describe(In, Settings, options);
        }

        /// Runs the source into the pipe and finishes it. The state lives
        /// for this call, so every run starts fresh.
        pub fn run(self: *const @This(), source: anytype, deps: anytype) !void {
            @setEvalBranchQuota(di.quota);
            const Source = @TypeOf(source);
            if (comptime !isSource(Source))
                @compileError("run expects a source first, such as fromSlice(items), found " ++ @typeName(Source));
            return drive(comptime meta(Source.Item), self.*, &source, deps);
        }
    };
}

/// `pipe(.{ a, b, c })` composes pipes in order.
pub fn pipe(ops: anytype) Pipe(@TypeOf(ops), sequence, {}) {
    return .{ .settings = ops };
}

pub fn isSource(S: type) bool {
    return @typeInfo(S) == .@"struct" and @hasDecl(S, "Item") and @hasDecl(S, "run");
}

fn sequence(In: type, Ops: type, _: void) Meta {
    if (!di.isTuple(Ops) or di.types(Ops).len == 0)
        @compileError("pipe expects a tuple of at least one pipe, found " ++ @typeName(Ops));
    var metas: [di.types(Ops).len]Meta = undefined;
    var T = In;
    for (di.types(Ops), &metas, 0..) |Op, *m, i| {
        if (T == End) @compileError("nothing can follow " ++ metas[i - 1].name ++ ": it is a sink");
        m.* = Meta.of(Op, T);
        T = m.Output;
    }
    const all = metas;
    return .{ .name = "pipe", .Output = T, .State = Chain(In, Ops, all), .spawns = anySpawns(&all) };
}

fn drive(comptime m: Meta, op: anytype, source: anytype, deps: anytype) !void {
    if (m.Output != End)
        @compileError("run needs a pipe that ends in a sink, and this one emits " ++ @typeName(m.Output) ++ ": end it with forEach(handler) or drain()");
    comptime di.check(@TypeOf(deps));
    const Source = @TypeOf(source.*);
    var state: m.State = undefined;
    initState(&state, op, deps);

    // A source is given the dependencies and the run's stop signal.
    var demand: scope.Demand = .{};
    const stop: scope.Stop = .{ .demand = &demand };
    const env = deps ++ .{stop};
    comptime di.check(@TypeOf(env));

    const Feed = struct {
        source: *const Source,
        env: @TypeOf(env),
        state: *m.State,
        stop: if (m.spawns) scope.Stop else void,

        pub fn push(self: *const @This(), item: Source.Item) !Flow {
            if (m.spawns and self.stop.requested()) return .done;
            return self.state.push(item, Closed{});
        }

        pub fn run(self: @This(), supervisor: *scope.Scope) !void {
            try self.source.run(self.env, &self);
            if (supervisor.active()) try finishState(self.state, Closed{});
        }
    };
    const feed: Feed = .{ .source = source, .env = env, .state = &state, .stop = if (m.spawns) stop else {} };
    if (!m.spawns) {
        try source.run(env, &feed);
        return finishState(&state, Closed{});
    }
    var supervisor: scope.Scope = .{ .io = di.get(deps, std.Io), .demand = &demand };
    try supervisor.run(tasksOf(m, &state, Closed{}, &demand) ++ .{feed});
}

/// Constructs a state in place from the pipe, or tuple, it is the state of.
pub fn initState(state: anytype, op: anytype, env: anytype) void {
    if (@hasDecl(@TypeOf(state.*), "init")) {
        state.init(if (comptime di.isTuple(@TypeOf(op))) op else op.settings, env);
    } else state.* = .{};
}

/// Tells a state that its input has ended.
pub fn finishState(state: anytype, down: anytype) !void {
    if (@hasDecl(@TypeOf(state.*), "finish")) return state.finish(down);
    return down.finish();
}

fn Chain(In: type, Ops: type, comptime metas: [di.types(Ops).len]Meta) type {
    return struct {
        const Self = @This();
        states: States(&metas),

        pub fn init(self: *Self, ops: Ops, env: anytype) void {
            inline for (&self.states, ops) |*state, op| initState(state, op, env);
        }

        // A link is what stage `i - 1` pushes to: stage `i`, with the link
        // to the stage after it. The last link is the tail the chain was
        // given. Each knows its successor by type, so advancing needs
        // neither an index at run time nor a lookup.
        fn Link(comptime i: usize, Tail: type) type {
            if (i == metas.len) return Tail;
            return struct {
                chain: *Self,
                tail: Tail,

                pub fn push(link: @This(), item: if (i == 0) In else metas[i - 1].Output) !Flow {
                    return link.chain.states[i].push(item, link.chain.at(i + 1, link.tail));
                }

                pub fn finish(link: @This()) !void {
                    return finishState(&link.chain.states[i], link.chain.at(i + 1, link.tail));
                }
            };
        }

        fn at(self: *Self, comptime i: usize, tail: anytype) Link(i, @TypeOf(tail)) {
            return if (i == metas.len) tail else .{ .chain = self, .tail = tail };
        }

        pub fn push(self: *Self, item: In, tail: anytype) !Flow {
            return self.at(0, tail).push(item);
        }

        pub fn finish(self: *Self, tail: anytype) !void {
            return self.at(0, tail).finish();
        }

        pub fn Tasks(Tail: type) type {
            var list: []const type = &.{};
            for (metas, 0..) |m, i| list = list ++ di.types(taskTypes(m, Link(i + 1, Tail)));
            return @Tuple(list);
        }

        // Stages in series share one demand: when any of them is done,
        // nothing before it is wanted.
        pub fn tasks(self: *Self, tail: anytype, demand: *scope.Demand) Tasks(@TypeOf(tail)) {
            var all: Tasks(@TypeOf(tail)) = undefined;
            comptime var n = 0;
            inline for (&self.states, 0..) |*state, i| {
                inline for (tasksOf(metas[i], state, self.at(i + 1, tail), demand)) |task| {
                    all[n] = task;
                    n += 1;
                }
            }
            return all;
        }
    };
}
