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
//! Pipe.custom(Implementation) calls push(&state, item, ctx) and optionally
//! finish(&state, ctx). Declare state for an initial value (default void)
//! and Output if the pipe changes types or ends the stream (End).
//! resource(T, acquire, release) provides T as a dependency, source or state.
//! Acquire returns T or initializes *T in place. Release takes *T and returns
//! void, or may be null. Both receive injected dependencies first.
//! A run acquires dependencies, source and state in that order. It releases
//! them in reverse after all tasks exit, including on failure or cancellation.
//! finish is for final emissions on normal completion (including early stop).
//! Definitions are comptime values. Use ctx.get(T) or ctx.call(f, .{item})
//! for run-specific values. Each occurrence and worker gets fresh state.
//!
//! Branch sends each item to every live path. Route takes the first match.
//! Paths that emit values share one downstream input. Queue and concurrent
//! buffer items by value, so borrowed data must stay valid until consumed.
const std = @import("std");
const Io = std.Io;
const core = @import("pipe.zig");
const di = @import("di.zig");
const types = @import("utils.zig");
const sources = @import("source.zig");

pub const Resource = di.Resource;
pub const resource = di.resource;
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

        pub fn push(_: *void, items: anytype, ctx: anytype) !Flow {
            for (items) |item| if (try ctx.push(item) == .done) return .done;
            return .more;
        }
    });
    return op.withMetadata("name", "flatten");
}

pub fn scan(comptime seed: anytype, comptime f: anytype) Pipe {
    const A = types.Accumulator("scan", @TypeOf(seed), f);
    const initial = if (di.isResource(@TypeOf(seed))) seed else @as(A, seed);
    const op: Pipe = .step(initial, struct {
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
        pub const state = if (di.isResource(@TypeOf(seed))) seed else @as(A, seed);
        pub const Output = A;

        pub fn push(value: *A, item: anytype, ctx: anytype) !Flow {
            const next = ctx.call(f, .{ value.*, item });
            comptime types.assertReducer("fold", A, @TypeOf(next));
            value.* = next;
            return .more;
        }

        pub fn finish(value: *A, ctx: anytype) !void {
            _ = try ctx.push(value.*);
        }
    });
    return op.withMetadata("name", "fold");
}

/// A route chooses the first matching case, even if the case has stopped.
pub fn when(comptime f: anytype, comptime ops: anytype) struct { predicate: @TypeOf(f), pipe: @TypeOf(ops) } {
    return .{ .predicate = f, .pipe = ops };
}

pub fn otherwise(comptime ops: anytype) @TypeOf(when(null, ops)) {
    return when(null, ops);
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
            const State = struct {
                pipes: layout.State = undefined,
                open: std.StaticBitSet(paths.len) = .full,
                join: core.Join(paths.len, layout.threaded) = .{},

                pub fn acquire(self: *@This(), ctx: anytype) !void {
                    self.* = .{};
                    try layout.acquire(&self.pipes, ctx);
                }

                pub fn release(self: *@This(), ctx: anytype) void {
                    layout.release(&self.pipes, ctx);
                }
            };
            return struct {
                pub const state = Resource(State){};
                pub const Output = layout.Output;
                pub const threaded = layout.threaded;

                pub fn launch(self: *State, tasks: anytype, ctx: anytype) !void {
                    inline for (layout.children, 0..) |Child, i| {
                        if (comptime types.threaded(Child)) try Child.launch(&self.pipes[i], tasks, self.join.to(i, ctx));
                    }
                }

                fn done(self: *State) bool {
                    return self.open.eql(.empty) or self.join.stopped();
                }

                pub fn push(self: *State, item: In, ctx: anytype) !Flow {
                    if (done(self)) return .done;
                    inline for (paths, layout.children, 0..) |path, Child, i| {
                        const always = mode == .branch or @TypeOf(path.predicate) == @TypeOf(null);
                        if (always or ctx.call(path.predicate, .{item})) {
                            const out = self.join.to(i, ctx);
                            const state_ptr = &self.pipes[i];
                            if (self.open.isSet(i) and try Child.push(state_ptr, item, out) == .done) {
                                self.open.unset(i);
                                if (threaded) core.stopInput(out, ctx.get(Io));
                                try core.finishPipe(Child, state_ptr, out);
                                if (done(self)) return .done;
                            }
                            if (mode == .route) return .more;
                        }
                    }
                    return .more;
                }

                pub fn finish(self: *State, ctx: anytype) !void {
                    inline for (&self.pipes, 0..) |*path, i| {
                        if (self.open.isSet(i)) try core.finishPipe(layout.children[i], path, self.join.to(i, ctx));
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
            const Impl = types.Implementation(ops, In);
            const initial = types.initial(Impl);
            const Child = di.Value(@TypeOf(initial));
            const State = struct {
                slots: [capacity]In = undefined,
                input: Io.Queue(In) = undefined,
                children: [count]Child = undefined,
                join: core.Join(count, true) = .{},
                remaining: std.atomic.Value(usize) = .init(count),
                drained: Io.Event = .unset,
                aborted: *Io.Event = undefined,

                pub fn acquire(s: *@This(), ctx: anytype) !void {
                    s.* = .{};
                    s.input = .init(&s.slots);
                    var ready: usize = 0;
                    errdefer releaseWorkers(ctx, s.children[0..ready]);
                    for (&s.children) |*child| {
                        try di.acquire(initial, child, ctx);
                        ready += 1;
                    }
                }

                pub fn release(s: *@This(), ctx: anytype) void {
                    releaseWorkers(ctx, &s.children);
                }

                fn releaseWorkers(ctx: anytype, children: []Child) void {
                    var it = std.mem.reverseIterator(children);
                    while (it.nextPtr()) |child| di.release(initial, child, ctx);
                }
            };
            return struct {
                pub const state = Resource(State){};
                pub const Output = types.output(Impl, In);
                pub const threaded = true;

                pub fn launch(s: *State, tasks: anytype, ctx: anytype) !void {
                    s.aborted = &tasks.aborted;
                    for (&s.children, 0..) |*child, i| {
                        const out = s.join.to(i, ctx);
                        if (comptime types.threaded(Impl)) try Impl.launch(child, tasks, out);
                        try tasks.spawn(work, .{ s, child, out });
                    }
                }

                pub fn push(s: *State, item: In, ctx: anytype) !Flow {
                    // A handler may have consumed cancellation before this push.
                    if (s.aborted.isSet()) return error.Canceled;
                    s.input.putOne(ctx.get(Io), item) catch |err| switch (err) {
                        error.Closed => return .done,
                        error.Canceled => return error.Canceled,
                    };
                    return .more;
                }

                fn work(s: *State, child: *Child, out: anytype) !void {
                    const io = out.get(Io);
                    // A producer in a nested merge can already be waiting for space.
                    errdefer s.input.close(io);
                    while (!s.aborted.isSet() and !s.join.stopped()) {
                        const item = s.input.getOne(io) catch |err| switch (err) {
                            error.Closed => break,
                            error.Canceled => return error.Canceled,
                        };
                        if (s.join.stopped()) break;
                        if (try Impl.push(child, item, out) == .done) {
                            core.stopInput(out, io);
                            break;
                        }
                    }
                    if (s.aborted.isSet()) return error.Canceled;
                    // A failed worker never marks its queue drained. The group
                    // cancels the waiting parent before it can finish the next pipe.
                    try core.finishPipe(Impl, child, out);
                    if (count == 1 or s.remaining.fetchSub(1, .acq_rel) == 1) {
                        s.input.close(io);
                        s.drained.set(io);
                    }
                }

                pub fn finish(s: *State, ctx: anytype) !void {
                    const io = ctx.get(Io);
                    s.input.close(io);
                    if (s.aborted.isSet()) return error.Canceled;
                    try s.drained.wait(io);
                }
            };
        }
    });

    return op
        .withMetadata("name", name)
        .withMetadata("capacity", capacity)
        .withMetadata("workers", count);
}
