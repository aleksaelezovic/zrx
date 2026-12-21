//! const total = z.pipe(.{ z.filter(even), z.fold(0, add), z.forEach(store) })
//!     .withMetadata("purpose", "sum even numbers");
//! try total.run(z.fromSlice(items), .{&result});
//!
//! A pipe ending in a sink runs with a source and dependencies keyed by type.
//! Each occurrence gets fresh state. Use `p.metadata.get("purpose")` at compile
//! time. A missing key yields null.
//!
//! map emits the exact handler result, including E!T. A downstream handler
//! receives that union and decides how to handle it. Predicates return bool,
//! effects return void, and reducers return their state type. Errors returned
//! by a source, push or finish fail the run.
//!
//! .step(initial) turns step(self, item, ctx) Step(T) into a pipe.
//! .init(initial) accepts a custom push(self, item, ctx) !Flow instead.
//! Both can finish(ctx). Use ctx.get(T) or ctx.call(handler, .{item}) for DI.
//! Output defaults to the input type. Declare Output as a type, a function
//! of the input type or End for a sink. For(In) specializes storage if needed.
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
pub const Step = core.Step;

pub fn map(comptime f: anytype) Pipe(Map(f)) {
    return .step(.{});
}

fn Map(comptime f: anytype) type {
    return struct {
        pub const metadata = .{ .name = "map" };

        pub fn Output(In: type) type {
            const Out = di.Output(f, &.{In});
            types.assertMap(Out);
            return Out;
        }

        pub fn step(_: *@This(), item: anytype, ctx: anytype) Step(Output(@TypeOf(item))) {
            return .{ .item = ctx.call(f, .{item}) };
        }
    };
}

pub fn filter(comptime predicate: anytype) Pipe(Filter(predicate)) {
    return .step(.{});
}

fn Filter(comptime predicate: anytype) type {
    return struct {
        pub const metadata = .{ .name = "filter" };

        pub fn step(_: *@This(), item: anytype, ctx: anytype) Step(@TypeOf(item)) {
            const pass = ctx.call(predicate, .{item});
            comptime types.assertPredicate("filter", @TypeOf(pass));
            return if (pass) .{ .item = item } else .{};
        }
    };
}

pub fn tap(comptime f: anytype) Pipe(Tap(f)) {
    return .step(.{});
}

fn Tap(comptime f: anytype) type {
    return struct {
        pub const metadata = .{ .name = "tap" };

        pub fn step(_: *@This(), item: anytype, ctx: anytype) Step(@TypeOf(item)) {
            const result = ctx.call(f, .{item});
            comptime types.assertEffect("tap", @TypeOf(result));
            return .{ .item = item };
        }
    };
}

pub fn takeWhile(comptime predicate: anytype) Pipe(TakeWhile(predicate)) {
    return .step(.{});
}

fn TakeWhile(comptime predicate: anytype) type {
    return struct {
        pub const metadata = .{ .name = "takeWhile" };

        pub fn step(_: *@This(), item: anytype, ctx: anytype) Step(@TypeOf(item)) {
            const pass = ctx.call(predicate, .{item});
            comptime types.assertPredicate("takeWhile", @TypeOf(pass));
            return if (pass) .{ .item = item } else .{ .flow = .done };
        }
    };
}

pub fn forEach(comptime f: anytype) Pipe(ForEach(f)) {
    return .step(.{});
}

fn ForEach(comptime f: anytype) type {
    return struct {
        pub const metadata = .{ .name = "forEach" };
        pub const Output = End;

        pub fn step(_: *@This(), item: anytype, ctx: anytype) Step(void) {
            const result = ctx.call(f, .{item});
            comptime types.assertEffect("forEach", @TypeOf(result));
            return .{};
        }
    };
}

pub fn drain() Pipe(Drain) {
    return .step(.{});
}

const Drain = struct {
    pub const metadata = .{ .name = "drain" };
    pub const Output = End;

    pub fn step(_: *Drain, _: anytype, _: anytype) Step(void) {
        return .{};
    }
};

pub fn take(n: usize) Pipe(Take) {
    return .step(.{ .remaining = n });
}

const Take = struct {
    pub const metadata = .{ .name = "take" };
    remaining: usize,

    pub fn step(self: *Take, item: anytype, _: anytype) Step(@TypeOf(item)) {
        if (self.remaining == 0) return .{ .flow = .done };
        self.remaining -= 1;
        return .{ .item = item, .flow = if (self.remaining == 0) .done else .more };
    }
};

pub fn skip(n: usize) Pipe(Skip) {
    return .step(.{ .remaining = n });
}

const Skip = struct {
    pub const metadata = .{ .name = "skip" };
    remaining: usize,

    pub fn step(self: *Skip, item: anytype, _: anytype) Step(@TypeOf(item)) {
        if (self.remaining == 0) return .{ .item = item };
        self.remaining -= 1;
        return .{};
    }
};

pub fn flatten() Pipe(Flatten) {
    return .init(.{});
}

const Flatten = struct {
    pub const metadata = .{ .name = "flatten" };
    pub const Output = types.element;

    pub fn push(_: *Flatten, items: anytype, down: anytype) !Flow {
        for (items) |item| if (try down.push(item) == .done) return .done;
        return .more;
    }
};

pub fn scan(seed: anytype, comptime f: anytype) Pipe(Scan(@TypeOf(seed), f)) {
    return .step(.{ .value = seed });
}

fn Scan(Seed: type, comptime f: anytype) type {
    const A = types.Accumulator("scan", Seed, f);
    return struct {
        pub const metadata = .{ .name = "scan" };
        pub const Output = A;
        value: A,

        pub fn step(self: *@This(), item: anytype, ctx: anytype) Step(A) {
            const next = ctx.call(f, .{ self.value, item });
            comptime types.assertReducer("scan", A, @TypeOf(next));
            self.value = next;
            return .{ .item = next };
        }
    };
}

pub fn fold(seed: anytype, comptime f: anytype) Pipe(Fold(@TypeOf(seed), f)) {
    return .init(.{ .value = seed });
}

fn Fold(Seed: type, comptime f: anytype) type {
    const A = types.Accumulator("fold", Seed, f);
    return struct {
        pub const metadata = .{ .name = "fold" };
        pub const Output = A;
        value: A,

        pub fn push(self: *@This(), item: anytype, ctx: anytype) !Flow {
            const next = ctx.call(f, .{ self.value, item });
            comptime types.assertReducer("fold", A, @TypeOf(next));
            self.value = next;
            return .more;
        }

        pub fn finish(self: *@This(), ctx: anytype) !void {
            _ = try ctx.push(self.value);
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
    return .init(.{ .paths = paths });
}

fn Branch(Ops: type) type {
    return struct {
        pub const metadata = .{ .name = "branch" };
        paths: Ops,

        pub fn For(In: type) type {
            const layout = types.paths("branch", In, Ops);
            return struct {
                pub const Output = layout.Output;
                pub const threaded = types.threaded(layout.Tuple);
                paths: Paths(layout.Tuple),

                pub fn initInPlace(self: *@This(), initial: Branch(Ops), tasks: anytype, down: anytype) !void {
                    self.paths = .{ .join = .init(down) };
                    inline for (initial.paths, 0..) |path, i|
                        try core.create(&self.paths.pipes[i], path, tasks, self.paths.join.to(i, down));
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
    return .init(.{ .cases = cases });
}

fn Route(Cases: type) type {
    return struct {
        pub const metadata = .{ .name = "route" };
        cases: Cases,

        pub fn For(In: type) type {
            const layout = types.route(In, Cases);
            return struct {
                pub const Output = layout.Output;
                pub const threaded = types.threaded(layout.Tuple);
                paths: Paths(layout.Tuple),

                pub fn initInPlace(self: *@This(), initial: Route(Cases), tasks: anytype, down: anytype) !void {
                    self.paths = .{ .join = .init(down) };
                    inline for (initial.cases, 0..) |case, i| {
                        try core.create(&self.paths.pipes[i], case.pipe, tasks, self.paths.join.to(i, down));
                    }
                }

                pub fn push(self: *@This(), item: In, down: anytype) !Flow {
                    if (self.paths.done()) return .done;
                    inline for (comptime types.fields(Cases), 0..) |C, i| {
                        if (C.always or down.call(C.predicate, .{item}))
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
    return .init(.{ .ops = ops });
}

/// Each worker gets a fresh pipe. Outputs are serialized in arrival order.
pub fn concurrent(comptime count: usize, ops: anytype) Pipe(Queue("concurrent", count, count, @TypeOf(ops))) {
    return .init(.{ .ops = ops });
}

fn Queue(comptime name: []const u8, comptime capacity: usize, comptime count: usize, Ops: type) type {
    if (capacity == 0) @compileError(name ++ " expects a count of at least 1");
    return struct {
        pub const metadata = .{ .name = name, .capacity = capacity, .workers = count };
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

                pub fn initInPlace(s: *@This(), initial: Queue(name, capacity, count, Ops), tasks: anytype, down: anytype) !void {
                    s.* = .{ .children = undefined, .join = .init(down), .aborted = &tasks.aborted };
                    s.input = .init(&s.slots);
                    for (&s.children, 0..) |*child, i| {
                        const out = s.join.to(i, down);
                        try core.create(child, initial.ops, tasks, out);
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
