//! const total = z.pipe(.{ z.filter(even), z.fold(0, add), z.forEach(store) })
//!     .withMetadata("purpose", "sum even numbers");
//! try total.run(z.fromSlice(items), .{&result});
//!
//! A pipe ending in a sink runs with a source and dependencies keyed by type.
//! Each occurrence gets fresh state. Use `p.metadata.get("purpose")` at compile
//! time. A missing key yields null.
//!
//! Branch sends each item to every live path. Route takes the first match.
//! Paths that emit values share one downstream input. Queue and concurrent
//! buffer items by value, so borrowed data must stay valid until consumed.
const std = @import("std");
const Io = std.Io;
const di = @import("di.zig");
const Pipe = @import("pipe.zig");
const types = @import("utils.zig");
const sources = @import("source.zig");

pub const pipe = Pipe.pipe;
pub const step = Pipe.step;
pub const fromSlice = sources.fromSlice;
pub const fromProducer = sources.fromProducer;
pub const merge = sources.merge;
pub const Stop = Pipe.Stop;
pub const Flow = Pipe.Flow;
pub const End = Pipe.End;
pub const Bound = di.Bound;

pub fn map(comptime f: anytype) Unary(.map, f) {
    return .{ .state = {} };
}
pub fn tap(comptime f: anytype) Unary(.tap, f) {
    return .{ .state = {} };
}
pub fn filter(comptime f: anytype) Unary(.filter, f) {
    return .{ .state = {} };
}
pub fn takeWhile(comptime f: anytype) Unary(.takeWhile, f) {
    return .{ .state = {} };
}
pub fn forEach(comptime f: anytype) Unary(.forEach, f) {
    return .{ .state = {} };
}
pub fn drain() Unary(.drain, discard) {
    return .{ .state = {} };
}
fn discard(_: anytype) void {}

/// A handler takes its dependencies followed by an item.
fn Unary(comptime action: enum { map, tap, filter, takeWhile, forEach, drain }, comptime f: anytype) type {
    const name: []const u8 = @tagName(action);
    const Step = struct {
        fn bind(In: type, _: type) type {
            const Call = di.Bound(f, &.{In});
            const Out = types.stepOutput(action, In, Call.Output);
            return struct {
                pub const Output = Out;
                call: Call,
                stopped: if (action == .takeWhile) bool else void = if (action == .takeWhile) false else {},

                pub fn init(_: void, env: anytype) @This() {
                    return .{ .call = .init(env) };
                }
            };
        }

        fn push(s: anytype, item: anytype, down: anytype) !Flow {
            if (action == .takeWhile and s.stopped) return .done;
            const result = try s.call.call(.{item});
            switch (action) {
                .map => return down.push(result),
                .tap => return down.push(item),
                .forEach, .drain => return .more,
                .filter, .takeWhile => {
                    if (result) return down.push(item);
                    if (action == .filter) return .more;
                    s.stopped = true;
                    return .done;
                },
            }
        }
    };
    return Pipe.init(.{ .name = name }, void, .{ .bind = Step.bind, .push = Step.push });
}

pub fn take(n: usize) Pipe.init(.{ .name = "take" }, usize, .{ .push = takeOne }) {
    return .{ .state = n };
}
fn takeOne(left: *usize, item: anytype, down: anytype) !Flow {
    if (left.* == 0) return .done;
    left.* -= 1;
    if (try down.push(item) == .done) return .done;
    return if (left.* == 0) .done else .more;
}

pub fn skip(n: usize) Pipe.init(.{ .name = "skip" }, usize, .{ .push = skipOne }) {
    return .{ .state = n };
}
fn skipOne(left: *usize, item: anytype, down: anytype) !Flow {
    if (left.* == 0) return down.push(item);
    left.* -= 1;
    return .more;
}

pub fn flatten() Pipe.init(.{ .name = "flatten" }, void, .{ .push = flattenAll, .output = types.element }) {
    return .{ .state = {} };
}
fn flattenAll(_: *void, items: anytype, down: anytype) !Flow {
    for (items) |item| if (try down.push(item) == .done) return .done;
    return .more;
}

pub fn scan(seed: anytype, comptime f: anytype) Reduce(.scan, @TypeOf(seed), f) {
    return .{ .state = seed };
}
pub fn fold(seed: anytype, comptime f: anytype) Reduce(.fold, @TypeOf(seed), f) {
    return .{ .state = seed };
}

fn Reduce(comptime mode: enum { scan, fold }, Seed: type, comptime f: anytype) type {
    const name: []const u8 = @tagName(mode);
    const A = types.Accumulator(name, Seed, f);
    const Reducer = struct {
        fn bind(In: type, _: type) type {
            const Call = di.Bound(f, &.{ A, In });
            if (Call.Output != A)
                @compileError(name ++ " expects a reducer that returns its state, a " ++ @typeName(A) ++ ", found one that returns " ++ @typeName(Call.Output));
            return struct {
                pub const Output = A;
                call: Call,
                value: A,
                pub fn init(seed: A, env: anytype) @This() {
                    return .{ .call = .init(env), .value = seed };
                }
            };
        }

        fn push(s: anytype, item: anytype, down: anytype) !Flow {
            s.value = try s.call.call(.{ s.value, item });
            if (mode == .scan) return down.push(s.value);
            return .more;
        }

        fn finish(s: anytype, down: anytype) !void {
            if (mode == .fold) _ = try down.push(s.value);
        }
    };
    return Pipe.init(.{ .name = name }, A, .{ .bind = Reducer.bind, .push = Reducer.push, .finish = Reducer.finish });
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

pub fn branch(paths: anytype) Split(false, @TypeOf(paths)) {
    return .{ .state = paths };
}

pub fn route(cases: anytype) Split(true, @TypeOf(cases)) {
    return .{ .state = cases };
}

fn Split(comptime first: bool, Cases: type) type {
    const Paths = struct {
        fn bind(In: type, _: type) type {
            const layout = types.paths(In, Cases, first);
            return struct {
                pub const Output = layout.Output;
                pub const threaded = types.threaded(layout.Tuple);
                paths: layout.Tuple,
                tests: layout.Tests,
                open: std.StaticBitSet(types.fields(Cases).len) = .full,
                join: Pipe.Join(types.fields(Cases).len, threaded),

                pub fn init(arms: Cases, env: anytype) @This() {
                    var s: @This() = .{ .paths = undefined, .tests = undefined, .join = .init(env) };
                    inline for (arms, 0..) |arm, i| {
                        if (first and !@TypeOf(arm).always) s.tests[i] = .init(env);
                        s.paths[i] = Pipe.asPipe(if (first) arm.pipe else arm).bind(In, env);
                    }
                    return s;
                }
            };
        }

        fn start(s: anytype, tasks: anytype, down: anytype) !void {
            inline for (&s.paths, 0..) |*path, i| try path.start(tasks, s.join.to(i, down));
        }

        fn push(s: anytype, item: anytype, down: anytype) !Flow {
            if (s.open.eql(.empty) or s.join.stopped()) return .done;
            inline for (&s.paths, 0..) |*path, i| {
                if (!first or @TypeOf(s.tests[i]) == void or try s.tests[i].call(.{item})) {
                    const out = s.join.to(i, down);
                    // A stopped case still owns items that match it.
                    if (s.open.isSet(i) and try path.push(item, out) == .done) {
                        s.open.unset(i);
                        if (@TypeOf(s.*).threaded) out.stop(s.join.io);
                        try path.finish(out);
                        if (s.open.eql(.empty) or s.join.stopped()) return .done;
                    }
                    if (first) return .more;
                }
            }
            return .more;
        }

        fn finish(s: anytype, down: anytype) !void {
            inline for (&s.paths, 0..) |*path, i| if (s.open.isSet(i)) try path.finish(s.join.to(i, down));
        }
    };
    return Pipe.init(.{ .name = if (first) "route" else "branch" }, Cases, .{
        .bind = Paths.bind,
        .start = Paths.start,
        .push = Paths.push,
        .finish = Paths.finish,
    });
}

/// One consumer, up to capacity items waiting.
pub fn queue(comptime capacity: usize, ops: anytype) Workers("queue", capacity, 1, @TypeOf(ops)) {
    return .{ .state = ops };
}

/// Each worker gets a fresh pipe. Outputs are serialized in arrival order.
pub fn concurrent(comptime count: usize, ops: anytype) Workers("concurrent", count, count, @TypeOf(ops)) {
    return .{ .state = ops };
}

fn Workers(comptime name: []const u8, comptime capacity: usize, comptime count: usize, Ops: type) type {
    if (capacity == 0) @compileError(name ++ " expects a count of at least 1");
    const Pool = struct {
        fn bind(In: type, _: type) type {
            if (@sizeOf(In) == 0) @compileError(name ++ " buffers its items, and a " ++ @typeName(In) ++ " has no size");
            const Child = types.AsPipe(Ops).Bound(In);
            return struct {
                pub const Output = Child.Output(In);
                pub const threaded = true;
                slots: [capacity]In = undefined,
                input: Io.Queue(In) = undefined,
                children: [count]Child,
                join: Pipe.Join(count, true),
                remaining: std.atomic.Value(usize) = .init(count),
                drained: Io.Event = .unset,
                aborted: *Io.Event = undefined,

                pub fn init(ops: Ops, env: anytype) @This() {
                    var s: @This() = .{ .children = undefined, .join = .init(env) };
                    for (&s.children) |*child| child.* = Pipe.asPipe(ops).bind(In, env);
                    return s;
                }
            };
        }

        fn start(s: anytype, tasks: anytype, down: anytype) !void {
            s.input = .init(&s.slots);
            s.aborted = &tasks.aborted;
            for (&s.children, 0..) |*child, i| {
                const out = s.join.to(i, down);
                try child.start(tasks, out);
                try tasks.spawn(work, .{ s, child, out });
            }
        }

        fn push(s: anytype, item: anytype, _: anytype) !Flow {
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

        fn finish(s: anytype, _: anytype) !void {
            s.input.close(s.join.io);
            if (s.aborted.isSet()) return error.Canceled;
            try s.drained.wait(s.join.io);
        }
    };
    return Pipe.init(.{ .name = name, .capacity = capacity, .workers = count }, Ops, .{
        .bind = Pool.bind,
        .start = Pool.start,
        .push = Pool.push,
        .finish = Pool.finish,
    });
}
