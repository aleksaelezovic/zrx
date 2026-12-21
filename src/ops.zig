//! const total = z.pipe(.{ z.filter(even), z.fold(0, add), z.forEach(store) })
//!     .withMetadata("purpose", "sum even numbers");
//! try total.run(z.fromSlice(items), .{&result});
//!
//! A pipe ending in a sink runs with a source and dependencies keyed by type.
//! Each occurrence gets fresh state. Use `p.metadata.get("purpose")` at compile
//! time. A missing key yields null.
//!
//! For a custom step, return Pipe(MyState) and construct it with .step(initial).
//! MyState.push(item, down) returns !Flow. Optional finish(down) emits final
//! values. Output defaults to the input type. Set Output to a type, End for
//! a sink, or a function of the input type. For(In) can specialize the state
//! itself when run sees the source. See take, flatten and map below.
//!
//! Branch sends each item to every live path. Route takes the first match.
//! Paths that emit values share one downstream input. Queue and concurrent
//! buffer items by value, so borrowed data must stay valid until consumed.
const std = @import("std");
const Io = std.Io;
const di = @import("di.zig");
const core = @import("pipe.zig");
const types = @import("utils.zig");
const sources = @import("source.zig");

pub const Pipe = core.Pipe;
pub const pipe = core.pipe;
pub const fromSlice = sources.fromSlice;
pub const fromProducer = sources.fromProducer;
pub const merge = sources.merge;
pub const Stop = core.Stop;
pub const Flow = core.Flow;
pub const End = core.End;
pub const Bound = di.Bound;

pub fn map(comptime f: anytype) Pipe(Map(f)) {
    return .step(.{});
}

fn Map(comptime f: anytype) type {
    return struct {
        pub const info = .{ .name = "map" };

        pub fn For(In: type) type {
            const Call = di.Bound(f, &.{In});
            types.assertMap(Call.Output);
            return struct {
                pub const Output = Call.Output;
                handler: Call,

                pub fn init(_: Map(f), env: anytype) @This() {
                    return .{ .handler = .init(env) };
                }

                pub fn push(self: *@This(), item: In, down: anytype) !Flow {
                    return down.push(try self.handler.call(.{item}));
                }
            };
        }
    };
}

pub fn filter(comptime f: anytype) Pipe(Filter(f)) {
    return .step(.{});
}

fn Filter(comptime f: anytype) type {
    return struct {
        pub const info = .{ .name = "filter" };

        pub fn For(In: type) type {
            const Call = di.Bound(f, &.{In});
            types.assertPredicate("filter", Call.Output);
            return struct {
                handler: Call,

                pub fn init(_: Filter(f), env: anytype) @This() {
                    return .{ .handler = .init(env) };
                }

                pub fn push(self: *@This(), item: In, down: anytype) !Flow {
                    if (try self.handler.call(.{item})) return down.push(item);
                    return .more;
                }
            };
        }
    };
}

pub fn tap(comptime f: anytype) Pipe(Tap(f)) {
    return .step(.{});
}

fn Tap(comptime f: anytype) type {
    return struct {
        pub const info = .{ .name = "tap" };

        pub fn For(In: type) type {
            const Call = di.Bound(f, &.{In});
            types.assertEffect("tap", Call.Output);
            return struct {
                handler: Call,

                pub fn init(_: Tap(f), env: anytype) @This() {
                    return .{ .handler = .init(env) };
                }

                pub fn push(self: *@This(), item: In, down: anytype) !Flow {
                    try self.handler.call(.{item});
                    return down.push(item);
                }
            };
        }
    };
}

pub fn takeWhile(comptime f: anytype) Pipe(TakeWhile(f)) {
    return .step(.{});
}

fn TakeWhile(comptime f: anytype) type {
    return struct {
        pub const info = .{ .name = "takeWhile" };

        pub fn For(In: type) type {
            const Call = di.Bound(f, &.{In});
            types.assertPredicate("takeWhile", Call.Output);
            return struct {
                handler: Call,
                stopped: bool = false,

                pub fn init(_: TakeWhile(f), env: anytype) @This() {
                    return .{ .handler = .init(env) };
                }

                pub fn push(self: *@This(), item: In, down: anytype) !Flow {
                    if (self.stopped) return .done;
                    if (try self.handler.call(.{item})) return down.push(item);
                    self.stopped = true;
                    return .done;
                }
            };
        }
    };
}

pub fn forEach(comptime f: anytype) Pipe(ForEach(f)) {
    return .step(.{});
}

fn ForEach(comptime f: anytype) type {
    return struct {
        pub const info = .{ .name = "forEach" };

        pub fn For(In: type) type {
            const Call = di.Bound(f, &.{In});
            types.assertEffect("forEach", Call.Output);
            return struct {
                pub const Output = End;
                handler: Call,

                pub fn init(_: ForEach(f), env: anytype) @This() {
                    return .{ .handler = .init(env) };
                }

                pub fn push(self: *@This(), item: In, _: anytype) !Flow {
                    try self.handler.call(.{item});
                    return .more;
                }
            };
        }
    };
}

pub fn drain() Pipe(Drain) {
    return .step(.{});
}

const Drain = struct {
    pub const info = .{ .name = "drain" };
    pub const Output = End;

    pub fn push(_: *Drain, _: anytype, _: anytype) !Flow {
        return .more;
    }
};

pub fn take(n: usize) Pipe(Take) {
    return .step(.{ .remaining = n });
}

const Take = struct {
    pub const info = .{ .name = "take" };
    remaining: usize,

    pub fn push(self: *Take, item: anytype, down: anytype) !Flow {
        if (self.remaining == 0) return .done;
        self.remaining -= 1;
        if (try down.push(item) == .done) return .done;
        return if (self.remaining == 0) .done else .more;
    }
};

pub fn skip(n: usize) Pipe(Skip) {
    return .step(.{ .remaining = n });
}

const Skip = struct {
    pub const info = .{ .name = "skip" };
    remaining: usize,

    pub fn push(self: *Skip, item: anytype, down: anytype) !Flow {
        if (self.remaining == 0) return down.push(item);
        self.remaining -= 1;
        return .more;
    }
};

pub fn flatten() Pipe(Flatten) {
    return .step(.{});
}

const Flatten = struct {
    pub const info = .{ .name = "flatten" };
    pub const Output = types.element;

    pub fn push(_: *Flatten, items: anytype, down: anytype) !Flow {
        for (items) |item| if (try down.push(item) == .done) return .done;
        return .more;
    }
};

pub fn scan(seed: anytype, comptime f: anytype) Pipe(Scan(@TypeOf(seed), f)) {
    return .step(.{ .seed = seed });
}

fn Scan(Seed: type, comptime f: anytype) type {
    const A = types.Accumulator("scan", Seed, f);
    return struct {
        pub const info = .{ .name = "scan" };
        seed: A,

        pub fn For(In: type) type {
            const Call = di.Bound(f, &.{ A, In });
            types.assertReducer("scan", A, Call.Output);
            return struct {
                pub const Output = A;
                value: A,
                handler: Call,

                pub fn init(initial: Scan(Seed, f), env: anytype) @This() {
                    return .{ .value = initial.seed, .handler = .init(env) };
                }

                pub fn push(self: *@This(), item: In, down: anytype) !Flow {
                    self.value = try self.handler.call(.{ self.value, item });
                    return down.push(self.value);
                }
            };
        }
    };
}

pub fn fold(seed: anytype, comptime f: anytype) Pipe(Fold(@TypeOf(seed), f)) {
    return .step(.{ .seed = seed });
}

fn Fold(Seed: type, comptime f: anytype) type {
    const A = types.Accumulator("fold", Seed, f);
    return struct {
        pub const info = .{ .name = "fold" };
        seed: A,

        pub fn For(In: type) type {
            const Call = di.Bound(f, &.{ A, In });
            types.assertReducer("fold", A, Call.Output);
            return struct {
                pub const Output = A;
                value: A,
                handler: Call,

                pub fn init(initial: Fold(Seed, f), env: anytype) @This() {
                    return .{ .value = initial.seed, .handler = .init(env) };
                }

                pub fn push(self: *@This(), item: In, _: anytype) !Flow {
                    self.value = try self.handler.call(.{ self.value, item });
                    return .more;
                }

                pub fn finish(self: *@This(), down: anytype) !void {
                    _ = try down.push(self.value);
                }
            };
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
        pub const always = @TypeOf(f) == @TypeOf(null);
        pipe: P,
    };
}

pub fn branch(paths: anytype) Pipe(Branch(@TypeOf(paths))) {
    return .step(.{ .paths = paths });
}

fn Branch(Ops: type) type {
    return struct {
        pub const info = .{ .name = "branch" };
        paths: Ops,

        pub fn For(In: type) type {
            const layout = types.paths("branch", In, Ops);
            return struct {
                pub const Output = layout.Output;
                pub const threaded = types.threaded(layout.Tuple);
                paths: Paths(layout.Tuple),

                pub fn initInPlace(self: *@This(), initial: Branch(Ops), env: anytype, tasks: anytype, down: anytype) !void {
                    self.paths = .{ .join = .init(env) };
                    inline for (initial.paths, 0..) |path, i|
                        try core.create(&self.paths.pipes[i], path, env, tasks, self.paths.join.to(i, down));
                }

                pub fn push(self: *@This(), item: In, down: anytype) !Flow {
                    if (self.paths.done()) return .done;
                    inline for (0..self.paths.pipes.len) |i|
                        if (try self.paths.push(i, item, down) == .done) return .done;
                    return .more;
                }

                pub fn finish(self: *@This(), down: anytype) !void {
                    try self.paths.finish(down);
                }
            };
        }
    };
}

pub fn route(cases: anytype) Pipe(Route(@TypeOf(cases))) {
    return .step(.{ .cases = cases });
}

fn Route(Cases: type) type {
    return struct {
        pub const info = .{ .name = "route" };
        cases: Cases,

        pub fn For(In: type) type {
            const layout = types.route(In, Cases);
            return struct {
                pub const Output = layout.Output;
                pub const threaded = types.threaded(layout.Tuple);
                paths: Paths(layout.Tuple),
                tests: layout.Tests,

                pub fn initInPlace(self: *@This(), initial: Route(Cases), env: anytype, tasks: anytype, down: anytype) !void {
                    self.paths = .{ .join = .init(env) };
                    inline for (initial.cases, 0..) |case, i| {
                        if (!@TypeOf(case).always) self.tests[i] = .init(env);
                        try core.create(&self.paths.pipes[i], case.pipe, env, tasks, self.paths.join.to(i, down));
                    }
                }

                pub fn push(self: *@This(), item: In, down: anytype) !Flow {
                    if (self.paths.done()) return .done;
                    inline for (&self.tests, 0..) |*predicate, i| {
                        if (@TypeOf(predicate.*) == void or try predicate.call(.{item}))
                            return self.paths.push(i, item, down);
                    }
                    return .more;
                }

                pub fn finish(self: *@This(), down: anytype) !void {
                    try self.paths.finish(down);
                }
            };
        }
    };
}

/// One path can finish early. Finish the rest once when the input ends.
fn Paths(Tuple: type) type {
    const count = types.fields(Tuple).len;
    const threaded = types.threaded(Tuple);
    return struct {
        pipes: Tuple = undefined,
        open: std.StaticBitSet(count) = .full,
        join: core.Join(count, threaded),

        fn done(self: *@This()) bool {
            return self.open.eql(.empty) or self.join.stopped();
        }

        fn push(self: *@This(), comptime i: usize, item: anytype, down: anytype) !Flow {
            if (!self.open.isSet(i)) return .more;
            const out = self.join.to(i, down);
            if (try self.pipes[i].push(item, out) == .more) return .more;
            self.open.unset(i);
            if (threaded) out.stop(self.join.io);
            try self.pipes[i].finish(out);
            return if (self.done()) .done else .more;
        }

        fn finish(self: *@This(), down: anytype) !void {
            inline for (&self.pipes, 0..) |*path, i| if (self.open.isSet(i)) try path.finish(self.join.to(i, down));
        }
    };
}

/// One consumer, up to capacity items waiting.
pub fn queue(comptime capacity: usize, ops: anytype) Pipe(Queue("queue", capacity, 1, @TypeOf(ops))) {
    return .step(.{ .ops = ops });
}

/// Each worker gets a fresh pipe. Outputs are serialized in arrival order.
pub fn concurrent(comptime count: usize, ops: anytype) Pipe(Queue("concurrent", count, count, @TypeOf(ops))) {
    return .step(.{ .ops = ops });
}

fn Queue(comptime name: []const u8, comptime capacity: usize, comptime count: usize, Ops: type) type {
    if (capacity == 0) @compileError(name ++ " expects a count of at least 1");
    return struct {
        pub const info = .{ .name = name, .capacity = capacity, .workers = count };
        ops: Ops,

        pub fn For(In: type) type {
            if (@sizeOf(In) == 0) @compileError(name ++ " buffers its items, and a " ++ @typeName(In) ++ " has no size");
            const Child = types.Instance(Ops, In);
            return struct {
                pub const Output = types.output(Child, In);
                pub const threaded = true;
                slots: [capacity]In = undefined,
                input: Io.Queue(In) = undefined,
                children: [count]Child,
                join: core.Join(count, true),
                remaining: std.atomic.Value(usize) = .init(count),
                drained: Io.Event = .unset,
                aborted: *Io.Event = undefined,

                pub fn initInPlace(s: *@This(), initial: Queue(name, capacity, count, Ops), env: anytype, tasks: anytype, down: anytype) !void {
                    s.* = .{ .children = undefined, .join = .init(env), .aborted = &tasks.aborted };
                    s.input = .init(&s.slots);
                    for (&s.children, 0..) |*child, i| {
                        const out = s.join.to(i, down);
                        try core.create(child, initial.ops, env, tasks, out);
                        try tasks.spawn(work, .{ s, child, out });
                    }
                }

                pub fn push(s: *@This(), item: In, _: anytype) !Flow {
                    // A handler may have consumed cancellation before this push.
                    if (s.aborted.isSet()) return error.Canceled;
                    s.input.putOne(s.join.io, item) catch |err| switch (err) {
                        error.Closed => return .done,
                        error.Canceled => return error.Canceled,
                    };
                    return .more;
                }

                fn work(s: anytype, child: anytype, out: anytype) !void {
                    const io = s.join.io;
                    // A producer in a nested merge can already be waiting for space.
                    errdefer s.input.close(io);
                    while (!s.aborted.isSet() and !s.join.stopped()) {
                        const item = s.input.getOne(io) catch |err| switch (err) {
                            error.Closed => break,
                            error.Canceled => return error.Canceled,
                        };
                        if (s.join.stopped()) break;
                        if (try child.push(item, out) == .done) {
                            out.stop(io);
                            break;
                        }
                    }
                    if (s.aborted.isSet()) return error.Canceled;
                    // A failed worker never marks its queue drained. The group
                    // cancels the waiting parent before it can finish the next pipe.
                    try child.finish(out);
                    if (count == 1 or s.remaining.fetchSub(1, .acq_rel) == 1) {
                        s.input.close(io);
                        s.drained.set(io);
                    }
                }

                pub fn finish(s: *@This(), _: anytype) !void {
                    s.input.close(s.join.io);
                    if (s.aborted.isSet()) return error.Canceled;
                    try s.drained.wait(s.join.io);
                }
            };
        }
    };
}
