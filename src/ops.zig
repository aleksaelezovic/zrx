//! Handlers take injected arguments first. A fallible mapping emits an error union.
//! A typed map or forEach handler must consume it before it can be discarded.
const core = @import("core.zig");
const check = core.check;
const transform = core.transform;
const Emit = core.Emit;

pub const Pipe = core.Pipe;
pub const pipe = core.pipe;
pub const Step = core.Step;
pub const Cancellation = core.Cancellation;
pub const Resource = core.Resource;
pub const resource = core.resource;
pub const fromSlice = core.fromSlice;
pub const fromProducer = core.fromProducer;

pub fn map(comptime f: anytype) Pipe {
    return transform(struct {
        fn Result(In: type) type {
            const T = core.HandlerOutput(f, &.{In});
            check.handlerInput(In, f);
            if (T == void) @compileError("map expects a handler that returns a value: use tap or forEach for an effect");
            return Emit(T);
        }

        pub fn apply(_: *@This(), env: anytype, item: anytype) Result(@TypeOf(item)) {
            return .{ .one = env.call(f, .{item}) };
        }
    }).withMetadata("name", "map");
}

pub fn filter(comptime predicate: anytype) Pipe {
    return transform(struct {
        pub fn apply(_: *@This(), env: anytype, item: anytype) Emit(@TypeOf(item)) {
            const keep = matches("filter", env, predicate, item);
            return if (keep) .{ .one = item } else .skip;
        }
    }).withMetadata("name", "filter");
}

pub fn tap(comptime f: anytype) Pipe {
    return transform(struct {
        pub fn apply(_: *@This(), env: anytype, item: anytype) Emit(@TypeOf(item)) {
            effect("tap", env, f, item);
            return .{ .one = item };
        }
    }).withMetadata("name", "tap");
}

pub fn forEach(comptime f: anytype) Pipe {
    return transform(struct {
        pub fn apply(_: *@This(), env: anytype, item: anytype) void {
            effect("forEach", env, f, item);
        }
    }).withMetadata("name", "forEach");
}

fn matches(comptime name: []const u8, env: anytype, comptime predicate: anytype, item: anytype) bool {
    comptime check.handlerInput(@TypeOf(item), predicate);
    const result = env.call(predicate, .{item});
    comptime check.assertPredicate(name, @TypeOf(result));
    return result;
}

fn effect(comptime name: []const u8, env: anytype, comptime f: anytype, item: anytype) void {
    comptime check.handlerInput(@TypeOf(item), f);
    comptime check.assertEffect(name, core.HandlerOutput(f, &.{@TypeOf(item)}));
    env.call(f, .{item});
}

pub fn drain() Pipe {
    return transform(struct {
        pub fn apply(_: *@This(), _: anytype, item: anytype) void {
            comptime check.assertHandled(@TypeOf(item), null);
        }
    }).withMetadata("name", "drain");
}

pub fn take(comptime n: usize) Pipe {
    return transform(struct {
        // A zero limit still receives one event to close its output.
        left: usize = @max(n, 1),

        pub fn stopped(self: *const @This()) bool {
            return self.left == 0;
        }

        pub fn finish(self: *@This()) void {
            self.left = 0;
        }

        pub fn apply(self: *@This(), _: anytype, item: anytype) Emit(@TypeOf(item)) {
            comptime check.assertHandled(@TypeOf(item), null);
            self.left -= 1;
            if (n == 0) return .stop;
            return if (self.left == 0) .{ .last = item } else .{ .one = item };
        }
    }).withMetadata("name", "take");
}

pub fn takeWhile(comptime predicate: anytype) Pipe {
    return transform(struct {
        done: bool = false,

        pub fn stopped(self: *const @This()) bool {
            return self.done;
        }

        pub fn finish(self: *@This()) void {
            self.done = true;
        }

        pub fn apply(self: *@This(), env: anytype, item: anytype) Emit(@TypeOf(item)) {
            const keep = matches("takeWhile", env, predicate, item);
            self.done = !keep;
            return if (keep) .{ .one = item } else .stop;
        }
    }).withMetadata("name", "takeWhile");
}

pub fn skip(comptime n: usize) Pipe {
    return transform(struct {
        left: usize = n,

        fn Result(In: type) type {
            check.assertHandled(In, null);
            return Emit(In);
        }

        pub fn slice(items: anytype) @TypeOf(items) {
            return items[@min(n, items.len)..];
        }

        pub fn apply(self: *@This(), _: anytype, item: anytype) Result(@TypeOf(item)) {
            if (self.left == 0) return .{ .one = item };
            self.left -= 1;
            return .skip;
        }
    }).withMetadata("name", "skip");
}

pub fn flatten() Pipe {
    return transform(struct {
        pub fn apply(_: *@This(), _: anytype, items: anytype) core.Many(@TypeOf(items)) {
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
        acc: A,

        pub fn init(env: anytype) @This() {
            return .{ .acc = core.initialValue(A, env, seed) };
        }

        pub fn apply(self: *@This(), env: anytype, item: anytype) Emit(A) {
            comptime check.handlerInput(@TypeOf(item), f);
            const next = env.call(f, .{ self.acc, item });
            comptime check.assertReducer(name, A, @TypeOf(next));
            self.acc = next;
            return if (mode == .scan) .{ .one = next } else .skip;
        }

        pub fn finish(self: *@This()) Emit(A) {
            return if (mode == .fold) .{ .one = self.acc } else .skip;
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
