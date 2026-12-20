//! A pipe describes what to build when its input type becomes known.
//! A run owns all mutable state, including each worker's copy of its pipe.
const std = @import("std");
const Io = std.Io;
const di = @import("di.zig");
const source = @import("source.zig");
const quota = 100_000;

pub const Flow = enum { more, done };
pub const End = opaque {};

pub const Pipe = struct {
    const Self = @This();
    const Builder = fn (comptime type) type;

    metadata: Metadata,
    Args: type,
    State: Builder,

    pub fn pipe(ops: anytype) define("pipe", @TypeOf(.{ops}), sequence, {}).Value() {
        return define("pipe", @TypeOf(.{ops}), sequence, {}).init(.{ops});
    }

    pub fn branch(paths: anytype) define("branch", @TypeOf(.{paths}), split, .all).Value() {
        return define("branch", @TypeOf(.{paths}), split, .all).init(.{paths});
    }

    pub fn route(cases: anytype) define("route", @TypeOf(.{cases}), split, .first).Value() {
        return define("route", @TypeOf(.{cases}), split, .first).init(.{cases});
    }

    /// One consumer, up to capacity items waiting.
    pub fn queue(comptime capacity: usize, ops: anytype) buffer("queue", @TypeOf(.{ops}), capacity, 1).Value() {
        return buffer("queue", @TypeOf(.{ops}), capacity, 1).init(.{ops});
    }

    /// Each worker gets private state. Workers serialize their output.
    pub fn concurrent(comptime workers: usize, ops: anytype) buffer("concurrent", @TypeOf(.{ops}), workers, workers).Value() {
        return buffer("concurrent", @TypeOf(.{ops}), workers, workers).init(.{ops});
    }

    /// StateFor(In) declares Output and push(self, item, down) !Flow.
    /// State defaults to .{} unless it defines init(self, args, env).
    /// An optional finish(self, down) emits final values and calls down.finish().
    pub fn step(comptime name: []const u8, args: anytype, comptime StateFor: Builder) leaf(name, @TypeOf(.{args}), StateFor).Value() {
        return leaf(name, @TypeOf(.{args}), StateFor).init(.{args});
    }

    /// Return a copy. Keys and values are known at compile time and cannot change execution.
    pub fn withMetadata(comptime self: Self, comptime key: []const u8, comptime value: anytype) Self {
        var result = self;
        result.metadata = self.metadata.put(key, value);
        return result;
    }

    /// Static pipes and pipes carrying settings use the same run.
    pub inline fn run(self: anytype, src: anytype, deps: anytype) !void {
        @setEvalBranchQuota(quota);
        const T = @TypeOf(self.*);
        const p = if (T == Self) self.* else T.descriptor;
        const Source = @TypeOf(src);
        if (comptime !source.isSource(Source))
            @compileError("run expects a source first, such as fromSlice(items), found " ++ @typeName(Source));
        const StateType = p.State(Source.Item);
        if (StateType.Output != End)
            @compileError("run needs a pipe that ends in a sink, and this one emits " ++ @typeName(StateType.Output) ++ ": end it with forEach(handler) or drain()");
        comptime di.check(@TypeOf(deps));
        var state: StateType = undefined;
        initState(&state, self.*, deps);

        var demand: Demand = .{};
        const stop: Stop = .{ .demand = &demand };
        const env = deps ++ .{stop};
        comptime di.check(@TypeOf(env));
        const threaded = comptime hasTasks(StateType);
        const Feed = struct {
            src: *const Source,
            env: @TypeOf(env),
            state: *StateType,
            stop: if (threaded) Stop else void,

            pub fn push(feed: *const @This(), item: Source.Item) !Flow {
                if (threaded and feed.stop.requested()) return .done;
                return feed.state.push(item, Closed{});
            }

            pub fn run(feed: @This(), supervisor: *Scope) !void {
                try feed.src.run(feed.env, &feed);
                if (supervisor.active()) try finishState(feed.state, Closed{});
            }
        };
        const feed: Feed = .{ .src = &src, .env = env, .state = &state, .stop = if (threaded) stop else {} };
        if (!threaded) {
            try src.run(env, &feed);
            return finishState(&state, Closed{});
        }
        var supervisor: Scope = .{ .io = di.get(deps, Io), .demand = &demand };
        try supervisor.run(state.tasks(Closed{}, &demand) ++ .{feed});
    }

    fn leaf(comptime name: []const u8, Args: type, comptime StateFor: Builder) Self {
        return .{ .Args = Args, .State = StateFor, .metadata = (Metadata{}).put("name", name) };
    }

    pub fn define(comptime name: []const u8, Args: type, comptime make: anytype, comptime options: anytype) Self {
        return leaf(name, Args, struct {
            fn state(comptime In: type) type {
                return make(In, Args, options);
            }
        }.state);
    }

    fn buffer(comptime name: []const u8, Args: type, comptime capacity: usize, comptime workers: usize) Self {
        if (capacity == 0) @compileError(name ++ " expects a count of at least 1");
        const p = define(name, Args, buffered, .{ name, capacity, workers });
        return p.withMetadata("capacity", capacity).withMetadata("workers", workers);
    }

    // Only pipes with runtime arguments need storage. The same descriptor
    // and run method are used either way.
    pub fn Value(comptime p: Self) type {
        if (@sizeOf(p.Args) == 0) return Self;
        return struct {
            pub const descriptor = p;
            comptime metadata: Metadata = p.metadata,
            args: p.Args,

            pub const run = Pipe.run;

            pub fn withMetadata(self: @This(), comptime key: []const u8, comptime value: anytype) p.withMetadata(key, value).Value() {
                return .{ .args = self.args };
            }
        };
    }

    pub fn init(comptime p: Self, args: p.Args) p.Value() {
        return if (p.Value() == Self) p else .{ .args = args };
    }
};

// Typed compile-time entries. Replacing a key can also change its value type.
const Metadata = struct {
    const Entry = struct { key: []const u8, Value: type };
    entries: []const Entry = &.{},

    fn put(comptime self: Metadata, comptime key: []const u8, comptime value: anytype) Metadata {
        @setEvalBranchQuota(quota);
        const item: Entry = .{ .key = key, .Value = struct {
            const data = value;
        } };
        for (self.entries, 0..) |entry, i| {
            if (std.mem.eql(u8, entry.key, key))
                return .{ .entries = self.entries[0..i] ++ .{item} ++ self.entries[i + 1 ..] };
        }
        return .{ .entries = self.entries ++ .{item} };
    }

    fn lookup(comptime self: Metadata, comptime key: []const u8) type {
        for (self.entries) |entry| if (std.mem.eql(u8, entry.key, key)) return entry.Value;
        return struct {
            const data = null;
        };
    }

    pub fn get(comptime self: Metadata, comptime key: []const u8) @TypeOf(self.lookup(key).data) {
        return self.lookup(key).data;
    }
};

const Closed = struct {
    pub fn finish(_: Closed) !void {}
};

fn description(comptime op: anytype) Pipe {
    const T = @TypeOf(op);
    if (T == Pipe) return op;
    if (di.isTuple(T)) return Pipe.define("pipe", @TypeOf(.{op}), sequence, {});
    if (@typeInfo(T) == .@"struct" and @hasDecl(T, "descriptor")) return T.descriptor;
    @compileError("expected a pipe or a tuple of pipes, found " ++ @typeName(T));
}

fn initState(state: anytype, op: anytype, env: anytype) void {
    if (!@hasDecl(@TypeOf(state.*), "init")) {
        state.* = .{};
        return;
    }
    const T = @TypeOf(op);
    // With a static pipe the tuple has only comptime fields, encoded in its type.
    const args = if (T == Pipe) @as(op.Args, undefined) else if (comptime di.isTuple(T)) .{op} else op.args;
    @call(.auto, @TypeOf(state.*).init, .{state} ++ args ++ .{env});
}

fn finishState(state: anytype, down: anytype) !void {
    if (@hasDecl(@TypeOf(state.*), "finish")) return state.finish(down);
    return down.finish();
}

fn hasTasks(S: type) bool {
    return @hasDecl(S, "threaded") and S.threaded;
}

// Sequence connects each output to the next input, including raw nested tuples.
fn sequence(In: type, Args: type, _: void) type {
    const Ops = di.types(Args)[0];
    if (!di.isTuple(Ops) or di.types(Ops).len == 0)
        @compileError("pipe expects a tuple of at least one pipe, found " ++ @typeName(Ops));
    // Only the comptime fields and the types of the remaining fields are read.
    const defs: Ops = undefined;
    var list: [di.types(Ops).len]type = undefined;
    var T = In;
    for (&list, 0..) |*S, i| {
        if (T == End) {
            const name = description(defs[i - 1]).metadata.get("name");
            const label = if (@TypeOf(name) == []const u8) name else "this pipe";
            @compileError("nothing can follow " ++ label ++ ": it is a sink");
        }
        S.* = description(defs[i]).State(T);
        T = S.*.Output;
    }
    const states = list;
    const spawns = for (states) |S| {
        if (hasTasks(S)) break true;
    } else false;
    return struct {
        const Self = @This();
        pub const Output = states[states.len - 1].Output;
        pub const threaded = spawns;
        states: @Tuple(&states),

        pub fn init(self: *Self, ops: Ops, env: anytype) void {
            inline for (&self.states, ops) |*state, op| initState(state, op, env);
        }

        // Every link knows the next input at compile time.
        fn Link(comptime i: usize, Tail: type) type {
            if (i == states.len) return Tail;
            return struct {
                chain: *Self,
                tail: Tail,

                pub fn push(link: @This(), item: if (i == 0) In else states[i - 1].Output) !Flow {
                    return link.chain.states[i].push(item, link.chain.at(i + 1, link.tail));
                }

                pub fn finish(link: @This()) !void {
                    return finishState(&link.chain.states[i], link.chain.at(i + 1, link.tail));
                }
            };
        }

        fn at(self: *Self, comptime i: usize, tail: anytype) Link(i, @TypeOf(tail)) {
            return if (i == states.len) tail else .{ .chain = self, .tail = tail };
        }

        pub fn push(self: *Self, item: In, tail: anytype) !Flow {
            return self.at(0, tail).push(item);
        }

        pub fn finish(self: *Self, tail: anytype) !void {
            return self.at(0, tail).finish();
        }

        pub fn Tasks(Tail: type) type {
            var jobs: []const type = &.{};
            for (states, 0..) |S, i| {
                if (hasTasks(S)) jobs = jobs ++ di.types(S.Tasks(Link(i + 1, Tail)));
            }
            return @Tuple(jobs);
        }

        // Stages in series share one demand: when any of them is done,
        // nothing before it is wanted.
        pub fn tasks(self: *Self, tail: anytype, demand: *Demand) Tasks(@TypeOf(tail)) {
            var all: Tasks(@TypeOf(tail)) = undefined;
            comptime var n = 0;
            inline for (&self.states, 0..) |*state, i| {
                if (comptime !hasTasks(states[i])) continue;
                inline for (state.tasks(self.at(i + 1, tail), demand)) |task| {
                    all[n] = task;
                    n += 1;
                }
            }
            return all;
        }
    };
}

/// A route chooses the first matching case, even if the case has stopped.
pub fn when(comptime predicate: anytype, ops: anytype) Case(predicate, @TypeOf(ops)) {
    return .{ .pipe = ops };
}

pub fn otherwise(ops: anytype) Case(null, @TypeOf(ops)) {
    return .{ .pipe = ops };
}

fn Case(comptime f: anytype, P: type) type {
    return struct {
        pub const predicate = f;
        const always = @TypeOf(f) == @TypeOf(null);
        pipe: P,
    };
}

fn split(In: type, Args: type, comptime how: enum { all, first }) type {
    const Cases = di.types(Args)[0];
    const name = if (how == .all) "branch" else "route";
    if (!di.isTuple(Cases) or di.types(Cases).len == 0)
        @compileError(name ++ " expects a tuple of at least one " ++ (if (how == .all) "pipe" else "case") ++ ", found " ++ @typeName(Cases));
    const cases = di.types(Cases);
    const n = cases.len;
    var children: [n]type = undefined;
    const defs: Cases = undefined;
    var checks: [n]type = undefined;
    var output: type = End;
    for (cases, 0..) |C, i| {
        const is_case = @typeInfo(C) == .@"struct" and @hasDecl(C, "predicate");
        if (how == .first and !is_case) @compileError("route expects cases: wrap each pipe in when(predicate, pipe) or otherwise(pipe)");
        if (how == .all and is_case) @compileError("branch gives every path each item: use route for when and otherwise");
        const always = how == .all or C.always;
        if (how == .first and always and i + 1 < n) @compileError("otherwise takes every item, so no case after it is reached: put it last");
        checks[i] = if (always) void else di.Bound(C.predicate, &.{In});
        if (!always and checks[i].Output != bool)
            @compileError("when expects a predicate that returns bool, found one that returns " ++ @typeName(checks[i].Output));
        children[i] = description(if (how == .all) defs[i] else defs[i].pipe).State(In);
        const T = children[i].Output;
        if (T != End) {
            if (output != End and output != T)
                @compileError(name ++ " expects its paths to emit one type, found " ++ @typeName(output) ++ " and " ++ @typeName(T));
            output = T;
        }
    }
    const states = children;
    const spawns = for (states) |S| {
        if (hasTasks(S)) break true;
    } else false;
    const Out = output;
    const Join = Input(n, spawns);
    const Tests = @Tuple(&checks);
    return struct {
        pub const Output = Out;
        pub const threaded = spawns;
        const Self = @This();
        paths: @Tuple(&states),
        tests: Tests,
        /// The paths that have not been finished.
        open: std.StaticBitSet(n) = .full,
        join: Join = .{},
        fork: if (spawns) Fork(n) else void,
        demand: if (spawns) *Demand else void,
        io: if (spawns) std.Io else void,

        pub fn init(self: *Self, arms: Cases, env: anytype) void {
            self.* = .{
                .paths = undefined,
                .tests = undefined,
                .fork = undefined,
                .demand = undefined,
                .io = if (spawns) di.get(env, std.Io) else {},
            };
            inline for (cases, 0..) |C, i| {
                if (how == .first and !C.always) self.tests[i] = .init(env);
                initState(&self.paths[i], if (how == .all) arms[i] else arms[i].pipe, env);
            }
        }

        pub fn push(self: *Self, item: In, down: anytype) !Flow {
            if (self.open.eql(.empty) or self.join.stopped()) return .done;
            const out = Join.connect(self, down);
            inline for (cases, 0..) |C, i| {
                if (how == .all or C.always or try self.tests[i].call(.{item})) {
                    // A case that is done still owns the items it matches.
                    if (self.open.isSet(i) and try self.paths[i].push(item, out) == .done) {
                        if (self.join.stopped()) return .done;
                        // Finishing a path can emit the last item wanted downstream.
                        self.open.unset(i);
                        if (spawns) self.fork.paths[i].withdraw(self.io);
                        try finishState(&self.paths[i], out);
                        if (self.open.eql(.empty) or self.join.stopped()) return .done;
                    }
                    if (how == .first) return .more;
                }
            }
            return .more;
        }

        pub fn finish(self: *Self, down: anytype) !void {
            const out = Join.connect(self, down);
            inline for (&self.paths, 0..) |*path, i| {
                if (self.open.isSet(i)) try finishState(path, out);
            }
        }

        pub fn stopInput(self: *Self) void {
            self.demand.withdraw(self.io);
        }

        pub fn Tasks(Down: type) type {
            var list: []const type = &.{};
            for (states) |S| {
                if (hasTasks(S)) list = list ++ di.types(S.Tasks(Join.Port(Self, Down)));
            }
            return @Tuple(list);
        }

        // Each path has a demand of its own. The split is done with its
        // input when every path is.
        pub fn tasks(self: *Self, down: anytype, parent: *Demand) Tasks(@TypeOf(down)) {
            self.demand = parent;
            self.fork.init(parent);
            const out = Join.connect(self, down);
            var all: Tasks(@TypeOf(down)) = undefined;
            comptime var at = 0;
            inline for (states, &self.paths, &self.fork.paths) |S, *path, *need| {
                if (comptime !hasTasks(S)) continue;
                inline for (path.tasks(out, need)) |task| {
                    all[at] = task;
                    at += 1;
                }
            }
            return all;
        }
    };
}

fn buffered(In: type, Args: type, comptime spec: anytype) type {
    const name, const n, const count = spec;
    if (@sizeOf(In) == 0) @compileError(name ++ " buffers its items, and a " ++ @typeName(In) ++ " has no size");
    const Child = description(@as(Args, undefined)[0]).State(In);
    const Join = Input(count, true);
    // Workers whose pipes start tasks each need a demand of their own.
    const nested = count > 1 and hasTasks(Child);
    return struct {
        pub const Output = Child.Output;
        pub const threaded = true;
        const Self = @This();
        io: Io,
        slots: [n]In,
        input: Io.Queue(In),
        children: [count]Child,
        demand: *Demand,
        join: Join,
        fork: if (nested) Fork(count) else void,
        /// The workers that still take items.
        wanting: if (count > 1) std.atomic.Value(usize) else void,

        pub fn init(self: *Self, child: anytype, env: anytype) void {
            self.io = di.get(env, Io);
            self.input = .init(&self.slots);
            self.join = .{};
            if (count > 1) self.wanting = .init(count);
            for (&self.children) |*state| initState(state, child, env);
        }

        pub fn push(self: *Self, item: In, _: anytype) !Flow {
            self.input.putOne(self.io, item) catch |err| switch (err) {
                error.Closed => return .done,
                error.Canceled => return error.Canceled,
            };
            return .more;
        }

        // The end travels with the items: the workers pass it on once
        // they have taken what is buffered.
        pub fn finish(self: *Self, _: anytype) !void {
            self.input.close(self.io);
        }

        pub fn stopInput(self: *Self) void {
            self.input.close(self.io);
            self.demand.withdraw(self.io);
        }

        pub fn Tasks(Down: type) type {
            const Out = Join.Port(Self, Down);
            const each = (if (hasTasks(Child)) di.types(Child.Tasks(Out)) else &[_]type{}) ++ .{Worker(Out)};
            var list: []const type = &.{};
            for (0..count) |_| list = list ++ each;
            return @Tuple(list);
        }

        pub fn tasks(self: *Self, down: anytype, demand: *Demand) Tasks(@TypeOf(down)) {
            self.demand = demand;
            if (nested) self.fork.init(demand);
            const out = Join.connect(self, down);
            var all: Tasks(@TypeOf(down)) = undefined;
            comptime var at = 0;
            inline for (&self.children, 0..) |*state, i| {
                const need = if (nested) &self.fork.paths[i] else demand;
                if (comptime hasTasks(Child)) {
                    inline for (state.tasks(out, need)) |task| {
                        all[at] = task;
                        at += 1;
                    }
                }
                all[at] = .{ .owner = self, .state = state, .down = out, .need = if (nested) need else {} };
                at += 1;
            }
            return all;
        }

        fn Worker(Down: type) type {
            return struct {
                owner: *Self,
                state: *Child,
                down: Down,
                need: if (nested) *Demand else void,

                /// The run has failed: nobody waits on the buffer again.
                pub fn abort(worker: @This()) void {
                    worker.owner.join.close();
                    worker.owner.input.close(worker.owner.io);
                }

                pub fn run(worker: @This(), supervisor: *Scope) !void {
                    const owner = worker.owner;
                    while (!owner.join.stopped()) {
                        const item = owner.input.getOne(owner.io) catch |err| switch (err) {
                            error.Closed => break,
                            error.Canceled => return error.Canceled,
                        };
                        if (owner.join.stopped()) break;
                        if (try worker.state.push(item, worker.down) == .done) {
                            if (nested) worker.need.withdraw(owner.io);
                            if (count == 1 or owner.wanting.fetchSub(1, .acq_rel) == 1) owner.stopInput();
                            break;
                        }
                    }
                    if (!supervisor.active()) return;
                    try finishState(worker.state, worker.down);
                }
            };
        }
    };
}

/// One input can have several producers. Only producers on different tasks
/// need a lock. The last producer forwards the end of the stream.
pub fn Input(comptime n: usize, comptime threaded: bool) type {
    const shared = threaded and n > 1;
    const counted = n > 1;
    return struct {
        const Self = @This();
        closed: if (threaded) std.atomic.Value(bool) else bool = if (threaded) .init(false) else false,
        mutex: if (shared) std.Io.Mutex else void = if (shared) .init else {},
        /// The producers that have not finished.
        open: if (shared) std.atomic.Value(usize) else if (counted) usize else void =
            if (shared) .init(n) else if (counted) n else {},

        pub fn stopped(self: *Self) bool {
            return if (threaded) self.closed.load(.acquire) else self.closed;
        }

        pub fn close(self: *Self) void {
            if (threaded) self.closed.store(true, .release) else self.closed = true;
        }

        /// One producer has nothing to share, and a sink takes nothing.
        pub fn Port(Owner: type, Down: type) type {
            if (!counted or Down == Closed) return Down;
            return struct {
                owner: *Owner,
                down: Down,

                pub fn push(port: @This(), item: anytype) !Flow {
                    const owner = port.owner;
                    const input = &owner.join;
                    if (shared) try input.mutex.lock(owner.io);
                    defer if (shared) input.mutex.unlock(owner.io);
                    if (input.stopped()) return .done;
                    errdefer input.close();
                    const flow = try port.down.push(item);
                    if (flow == .done) {
                        input.close();
                        if (shared) owner.stopInput();
                    }
                    return flow;
                }

                pub fn finish(port: @This()) !void {
                    const input = &port.owner.join;
                    if (shared) {
                        if (input.open.fetchSub(1, .acq_rel) != 1) return;
                    } else {
                        input.open -= 1;
                        if (input.open != 0) return;
                    }
                    return port.down.finish();
                }
            };
        }

        pub fn connect(owner: anytype, down: anytype) Port(@TypeOf(owner.*), @TypeOf(down)) {
            if (!counted or @TypeOf(down) == Closed) return down;
            return .{ .owner = owner, .down = down };
        }
    };
}

/// The run's signal to a source that nothing more is wanted. A source
/// that waits for something else than a push asks for it, by type, and
/// returns when it is set. A push answers `.done` either way.
pub const Stop = struct {
    demand: *Demand,

    pub fn requested(self: Stop) bool {
        return self.demand.event.isSet();
    }

    pub fn wait(self: Stop, io: Io) Io.Cancelable!void {
        return self.demand.event.wait(io);
    }
};

/// Whether input is still wanted. The root belongs to the run. A split
/// gives each path a child, and is done when all of them are. Pipes in
/// series share one.
const Demand = struct {
    parent: ?*Demand = null,
    siblings: *std.atomic.Value(usize) = undefined,
    completed: std.atomic.Value(bool) = .init(false),
    event: Io.Event = .unset,

    pub fn withdraw(self: *Demand, io: Io) void {
        var node = self;
        while (true) {
            if (node.completed.swap(true, .acq_rel)) return;
            const parent = node.parent orelse return node.event.set(io);
            if (node.siblings.fetchSub(1, .acq_rel) != 1) return;
            node = parent;
        }
    }
};

fn Fork(comptime n: usize) type {
    return struct {
        remaining: std.atomic.Value(usize),
        paths: [n]Demand,

        pub fn init(self: *@This(), parent: *Demand) void {
            self.remaining = .init(n);
            for (&self.paths) |*path| path.* = .{ .parent = parent, .siblings = &self.remaining };
        }
    };
}

/// Starts every task of a run and waits for them in one place. A task is a
/// value with `run(self, *Scope) !void`, and `abort(self)` if something
/// could wait on it after the run has failed. The first failure is the
/// run's: the others are aborted, asked to cancel and joined.
pub const Scope = struct {
    const Outcome = enum { running, failed, unlaunched, cancelled };
    mutex: Io.Mutex = .init,
    outcome: Outcome = .running,
    changed: Io.Event = .unset,
    remaining: usize = 0,
    io: Io,
    // A failed task signals the producer directly, even if it never waits.
    demand: *Demand,

    /// Whether the run is still without a failure. A task asks before it
    /// finishes its pipe: the end of a stream that failed is not passed on.
    fn active(self: *Scope) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.outcome == .running;
    }

    fn settle(self: *Scope, outcome: Outcome) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (outcome == .cancelled or self.outcome == .running) self.outcome = outcome;
        self.demand.withdraw(self.io);
        self.changed.set(self.io);
    }

    fn Runner(Task: type, Errors: type) type {
        return struct {
            fn start(scope: *Scope, task: Task, failure: *Errors) void {
                const result = task.run(scope);
                scope.mutex.lockUncancelable(scope.io);
                defer scope.mutex.unlock(scope.io);
                if (result) |_| {} else |err| {
                    if (scope.outcome == .running) {
                        scope.outcome = .failed;
                        failure.* = err;
                        scope.demand.withdraw(scope.io);
                    }
                }
                scope.remaining -= 1;
                if (scope.remaining == 0 or scope.outcome != .running) scope.changed.set(scope.io);
            }
        };
    }

    pub fn run(self: *Scope, tasks: anytype) !void {
        const Errors = comptime blk: {
            var E: type = error{};
            for (di.types(@TypeOf(tasks))) |Task| {
                const R = @typeInfo(@TypeOf(Task.run)).@"fn".return_type.?;
                E = E || @typeInfo(R).error_union.error_set;
            }
            break :blk E;
        };
        var failure: Errors = undefined;
        var group: Io.Group = .init;
        self.remaining = tasks.len;
        // Keep the caller's cancellation pending through task creation.
        const previous = self.io.swapCancelProtection(.blocked);
        inline for (tasks) |task| {
            if (self.active()) group.concurrent(self.io, Runner(@TypeOf(task), Errors).start, .{ self, task, &failure }) catch {
                self.settle(.unlaunched);
            };
        }
        _ = self.io.swapCancelProtection(previous);
        self.changed.wait(self.io) catch self.settle(.cancelled);
        if (!self.active()) {
            inline for (tasks) |task| if (@hasDecl(@TypeOf(task), "abort")) task.abort();
        }
        group.cancel(self.io);
        try self.io.checkCancel();
        switch (self.outcome) {
            .running => {},
            .cancelled => return error.Canceled,
            .unlaunched => return error.ConcurrencyUnavailable,
            .failed => return failure,
        }
    }
};
