//! Handlers take injected arguments first. A fallible mapping emits an error union.
//! A typed map or forEach handler must consume it before it can be discarded.
const core = @import("core.zig");
const check = core.check;
const transform = core.transform;
const Emit = core.Emit;

pub const Pipe = core.Pipe;
pub const pipe = core.pipe;
pub const Step = core.Step;
pub const Cancellation = core.source.Cancellation;
pub const Resource = core.di.Resource;
pub const resource = core.di.resource;
pub const fromSlice = core.source.fromSlice;
pub const fromProducer = core.source.fromProducer;

pub fn map(comptime f: anytype) Pipe {
    return transform(struct {
        fn Result(In: type) type {
            const T = core.di.Output(f, &.{In});
            check.handlerInput(In, f);
            if (T == void)
                @compileError("map expects a handler that returns a value: use tap or forEach for an effect");
            return Emit(T);
        }

        pub fn apply(_: *void, env: anytype, item: anytype) Result(@TypeOf(item)) {
            return .{ .one = env.call(f, .{item}) };
        }
    }).withMetadata("name", "map");
}

pub fn filter(comptime predicate: anytype) Pipe {
    return transform(struct {
        pub fn apply(_: *void, env: anytype, item: anytype) Emit(@TypeOf(item)) {
            return if (matches("filter", env, predicate, item)) .{ .one = item } else .skip;
        }
    }).withMetadata("name", "filter");
}

fn matches(comptime name: []const u8, env: anytype, comptime predicate: anytype, item: anytype) bool {
    comptime check.handlerInput(@TypeOf(item), predicate);
    const result = env.call(predicate, .{item});
    comptime check.assertPredicate(name, @TypeOf(result));
    return result;
}

pub fn tap(comptime f: anytype) Pipe {
    return effect(.tap, f);
}

pub fn forEach(comptime f: anytype) Pipe {
    return effect(.forEach, f);
}

fn effect(comptime mode: enum { tap, forEach }, comptime f: anytype) Pipe {
    const name = @tagName(mode);
    return transform(struct {
        pub fn apply(_: *void, env: anytype, item: anytype) if (mode == .tap) Emit(@TypeOf(item)) else void {
            comptime check.handlerInput(@TypeOf(item), f);
            const T = core.di.Output(f, &.{@TypeOf(item)});
            if (T != void)
                @compileError(name ++ " expects a handler that returns nothing, found one that returns " ++
                    @typeName(T) ++ ": use map to emit it");
            env.call(f, .{item});
            if (mode == .tap) return .{ .one = item };
        }
    }).withMetadata("name", name);
}

pub fn drain() Pipe {
    return transform(struct {
        pub fn apply(_: *void, _: anytype, item: anytype) void {
            comptime check.assertHandled(@TypeOf(item), null);
        }
    }).withMetadata("name", "drain");
}

// A leading skip can bypass apply. Check the input when inferring the result.
fn CheckedEmit(In: type) type {
    check.assertHandled(In, null);
    return Emit(In);
}

pub fn take(comptime n: usize) Pipe {
    return transform(struct {
        // A zero limit still receives one event to close its output.
        pub const initial: usize = @max(n, 1);
        pub const closed = 0;

        pub fn apply(left: *usize, _: anytype, item: anytype) CheckedEmit(@TypeOf(item)) {
            left.* -= 1;
            return if (n == 0) .skip else .{ .one = item };
        }
    }).withMetadata("name", "take");
}

pub fn takeWhile(comptime predicate: anytype) Pipe {
    return transform(struct {
        pub const initial = false;
        pub const closed = true;

        pub fn apply(done: *bool, env: anytype, item: anytype) Emit(@TypeOf(item)) {
            done.* = !matches("takeWhile", env, predicate, item);
            return if (done.*) .skip else .{ .one = item };
        }
    }).withMetadata("name", "takeWhile");
}

pub fn skip(comptime n: usize) Pipe {
    return transform(struct {
        pub const initial = n;

        pub fn slice(items: anytype) @TypeOf(items) {
            return items[@min(n, items.len)..];
        }

        pub fn apply(left: *usize, _: anytype, item: anytype) CheckedEmit(@TypeOf(item)) {
            if (left.* == 0) return .{ .one = item };
            left.* -= 1;
            return .skip;
        }
    }).withMetadata("name", "skip");
}

pub fn flatten() Pipe {
    return transform(struct {
        pub fn apply(_: *void, _: anytype, items: anytype) core.Many(@TypeOf(items)) {
            return .{ .many = items };
        }
    }).withMetadata("name", "flatten");
}

/// Emit the accumulator after each item. A type names a seed supplied to run.
pub fn scan(comptime seed: anytype, comptime f: anytype) Pipe {
    return reduce(.scan, seed, f);
}

/// Emit the accumulator once at the end, even when the input is empty.
pub fn fold(comptime seed: anytype, comptime f: anytype) Pipe {
    return reduce(.fold, seed, f);
}

fn reduce(comptime mode: enum { scan, fold }, comptime seed: anytype, comptime f: anytype) Pipe {
    const name = @tagName(mode);
    const A = check.Accumulator(name, seed, f);
    return transform(struct {
        pub const initial = if (@TypeOf(seed) == type) seed else @as(A, seed);

        pub fn apply(acc: *A, env: anytype, item: anytype) Emit(A) {
            comptime check.handlerInput(@TypeOf(item), f);
            const next = env.call(f, .{ acc.*, item });
            if (@TypeOf(next) != A)
                @compileError(name ++ " expects a reducer that returns its state, a " ++
                    @typeName(A) ++ ", found one that returns " ++ @typeName(@TypeOf(next)));
            acc.* = next;
            return if (mode == .scan) .{ .one = next } else .skip;
        }

        pub fn finish(acc: *A) Emit(A) {
            return if (mode == .fold) .{ .one = acc.* } else .skip;
        }
    }).withMetadata("name", name);
}

/// A route chooses the first matching case, even if the case has stopped.
pub fn when(comptime f: anytype, comptime ops: anytype) struct { predicate: @TypeOf(f), pipe: @TypeOf(ops) } {
    return .{ .predicate = f, .pipe = ops };
}

pub fn otherwise(comptime ops: anytype) @TypeOf(when(null, ops)) {
    return when(null, ops);
}

pub fn branch(comptime paths: anytype) Pipe {
    return core.fork(.branch, paths);
}

pub fn route(comptime cases: anytype) Pipe {
    return core.fork(.route, cases);
}

/// A bounded queue. The remaining pipe runs on its single worker.
pub fn queue(comptime capacity: usize) Pipe {
    if (capacity == 0) @compileError("queue needs a positive capacity");
    return core.worker(capacity, 1, null).withMetadata("name", "queue");
}

/// Each worker has its own synchronous pipe. Output is serialized, in completion order.
pub fn concurrent(comptime n: usize, comptime ops: anytype) Pipe {
    if (n == 0) @compileError("concurrent needs a positive worker count");
    const child = core.normalize(ops);
    if (child.implementation.parallel) @compileError("concurrent expects synchronous workers");
    return core.worker(n, n, child).withMetadata("name", "concurrent");
}
