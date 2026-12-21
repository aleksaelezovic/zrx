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
//! Pipe.step(initial, f) calls f(&state, item, ctx) for each input.
//! A step returns Step(T) to emit T or Step(void) to end the pipe.
//! Pipe.custom(State) uses push(self, item, ctx) !Flow and optional finish.
//! Declare Output if push changes the item type. State.init(ctx) can read
//! dependencies once at setup. State.For(In) can specialize storage.
//! Definitions are comptime values. Use ctx.get(T) or ctx.call(f, .{item})
//! for run-specific values. Each occurrence and worker gets fresh state.
//!
//! Branch sends each item to every live path. Route takes the first match.
//! Paths that emit values share one downstream input. Queue and concurrent
//! buffer items by value, so borrowed data must stay valid until consumed.
const std = @import("std");
const Io = std.Io;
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

pub fn map(comptime f: anytype) Pipe {
    const op: Pipe = .step({}, struct {
        fn step(_: *void, item: anytype, ctx: anytype) Step(types.mapOutput(f, @TypeOf(item))) {
            return .{ .item = ctx.call(f, .{item}) };
        }
    }.step);

    return op.withMetadata("name", "map");
}

pub fn filter(comptime predicate: anytype) Pipe {
    const op: Pipe = .step({}, struct {
        fn step(_: *void, item: anytype, ctx: anytype) Step(@TypeOf(item)) {
            const pass = ctx.call(predicate, .{item});
            comptime types.assertPredicate("filter", @TypeOf(pass));
            return if (pass) .{ .item = item } else .{};
        }
    }.step);

    return op.withMetadata("name", "filter");
}

pub fn tap(comptime f: anytype) Pipe {
    const op: Pipe = .step({}, struct {
        fn step(_: *void, item: anytype, ctx: anytype) Step(@TypeOf(item)) {
            const result = ctx.call(f, .{item});
            comptime types.assertEffect("tap", @TypeOf(result));
            return .{ .item = item };
        }
    }.step);

    return op.withMetadata("name", "tap");
}

pub fn takeWhile(comptime predicate: anytype) Pipe {
    const op: Pipe = .step({}, struct {
        fn step(_: *void, item: anytype, ctx: anytype) Step(@TypeOf(item)) {
            const pass = ctx.call(predicate, .{item});
            comptime types.assertPredicate("takeWhile", @TypeOf(pass));
            return if (pass) .{ .item = item } else .{ .flow = .done };
        }
    }.step);

    return op.withMetadata("name", "takeWhile");
}

pub fn forEach(comptime f: anytype) Pipe {
    const op: Pipe = .step({}, struct {
        fn step(_: *void, item: anytype, ctx: anytype) Step(void) {
            const result = ctx.call(f, .{item});
            comptime types.assertEffect("forEach", @TypeOf(result));
            return .{};
        }
    }.step);

    return op.withMetadata("name", "forEach");
}

pub fn drain() Pipe {
    const op: Pipe = .step({}, struct {
        fn step(_: *void, _: anytype, _: anytype) Step(void) {
            return .{};
        }
    }.step);

    return op.withMetadata("name", "drain");
}

pub fn take(comptime n: usize) Pipe {
    const op: Pipe = .step(n, struct {
        fn step(remaining: *usize, item: anytype, _: anytype) Step(@TypeOf(item)) {
            if (n == 0) return .{ .flow = .done };
            remaining.* -= 1;
            return .{ .item = item, .flow = if (remaining.* == 0) .done else .more };
        }
    }.step);

    return op.withMetadata("name", "take");
}

pub fn skip(comptime n: usize) Pipe {
    const op: Pipe = .step(n, struct {
        fn step(remaining: *usize, item: anytype, _: anytype) Step(@TypeOf(item)) {
            if (remaining.* == 0) return .{ .item = item };
            remaining.* -= 1;
            return .{};
        }
    }.step);

    return op.withMetadata("name", "skip");
}

pub fn flatten() Pipe {
    const op: Pipe = .custom(struct {
        pub const Output = types.element;

        pub fn push(_: *@This(), items: anytype, ctx: anytype) !Flow {
            for (items) |item| if (try ctx.push(item) == .done) return .done;
            return .more;
        }
    });

    return op.withMetadata("name", "flatten");
}

pub fn scan(comptime seed: anytype, comptime f: anytype) Pipe {
    const A = types.Accumulator("scan", @TypeOf(seed), f);
    const op: Pipe = .step(@as(A, seed), struct {
        fn step(value: *A, item: anytype, ctx: anytype) Step(A) {
            const next = ctx.call(f, .{ value.*, item });
            comptime types.assertReducer("scan", A, @TypeOf(next));
            value.* = next;
            return .{ .item = next };
        }
    }.step);

    return op.withMetadata("name", "scan");
}

pub fn fold(comptime seed: anytype, comptime f: anytype) Pipe {
    const A = types.Accumulator("fold", @TypeOf(seed), f);
    const op: Pipe = .custom(struct {
        pub const Output = A;
        value: A = seed,

        pub fn push(self: *@This(), item: anytype, ctx: anytype) !Flow {
            const next = ctx.call(f, .{ self.value, item });
            comptime types.assertReducer("fold", A, @TypeOf(next));
            self.value = next;
            return .more;
        }

        pub fn finish(self: *@This(), ctx: anytype) !void {
            _ = try ctx.push(self.value);
        }
    });

    return op.withMetadata("name", "fold");
}

/// A route chooses the first matching case, even if the case has stopped.
pub fn when(comptime predicate: anytype, comptime ops: anytype) Case(predicate, @TypeOf(ops)) {
    return .{ .pipe = ops };
}

pub fn otherwise(comptime ops: anytype) Case(null, @TypeOf(ops)) {
    return .{ .pipe = ops };
}

fn Case(comptime f: anytype, P: type) type {
    return struct {
        pub const predicate = f;
        pub const always = @TypeOf(f) == @TypeOf(null);
        pipe: P,
    };
}

pub fn branch(comptime paths: anytype) Pipe {
    return fanOut(.branch, paths);
}

pub fn route(comptime cases: anytype) Pipe {
    return fanOut(.route, cases);
}

/// Branch visits every path. Route stops at the first match, even if closed.
fn fanOut(comptime mode: enum { branch, route }, comptime paths: anytype) Pipe {
    const op: Pipe = .custom(struct {
        pub fn For(In: type) type {
            const layout = types.paths(mode, In, paths);
            return struct {
                pub const Output = layout.Output;
                pub const threaded = types.threaded(layout.Tuple);
                pipes: layout.Tuple = undefined,
                open: std.StaticBitSet(paths.len) = .full,
                join: core.Join(paths.len, threaded),

                pub fn initInPlace(self: *@This(), tasks: anytype, down: anytype) !void {
                    self.* = .{ .join = .init(down) };
                    inline for (&self.pipes, 0..) |*child, i|
                        try core.create(child, tasks, self.join.to(i, down));
                }

                fn done(self: *@This()) bool {
                    return self.open.eql(.empty) or self.join.stopped();
                }

                pub fn push(self: *@This(), item: In, down: anytype) !Flow {
                    if (self.done()) return .done;
                    inline for (paths, 0..) |path, i| {
                        const C = @TypeOf(path);
                        if (mode == .branch or C.always or down.call(C.predicate, .{item})) {
                            const out = self.join.to(i, down);
                            if (self.open.isSet(i) and try self.pipes[i].push(item, out) == .done) {
                                self.open.unset(i);
                                if (threaded) out.stop(self.join.io);
                                try core.finishChild(&self.pipes[i], out);
                                if (self.done()) return .done;
                            }
                            if (mode == .route) return .more;
                        }
                    }
                    return .more;
                }

                pub fn finish(self: *@This(), down: anytype) !void {
                    inline for (&self.pipes, 0..) |*path, i| {
                        if (self.open.isSet(i)) try core.finishChild(path, self.join.to(i, down));
                    }
                }
            };
        }
    });

    return op.withMetadata("name", @tagName(mode));
}

/// One consumer, up to capacity items waiting.
pub fn queue(comptime capacity: usize, comptime ops: anytype) Pipe {
    return workers("queue", capacity, 1, ops);
}

/// Each worker gets a fresh pipe. Outputs are serialized in arrival order.
pub fn concurrent(comptime count: usize, comptime ops: anytype) Pipe {
    return workers("concurrent", count, count, ops);
}

fn workers(comptime name: []const u8, comptime capacity: usize, comptime count: usize, comptime ops: anytype) Pipe {
    if (capacity == 0) @compileError(name ++ " expects a count of at least 1");
    const op: Pipe = .custom(struct {
        pub fn For(In: type) type {
            if (@sizeOf(In) == 0) @compileError(name ++ " buffers its items, and a " ++ @typeName(In) ++ " has no size");
            const Child = types.Instance(ops, In);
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

                pub fn initInPlace(s: *@This(), tasks: anytype, down: anytype) !void {
                    s.* = .{ .children = undefined, .join = .init(down), .aborted = &tasks.aborted };
                    s.input = .init(&s.slots);
                    for (&s.children, 0..) |*child, i| {
                        const out = s.join.to(i, down);
                        try core.create(child, tasks, out);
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
                    try core.finishChild(child, out);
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
    });

    return op
        .withMetadata("name", name)
        .withMetadata("capacity", capacity)
        .withMetadata("workers", count);
}
