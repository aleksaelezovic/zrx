//! Handlers take injected arguments first. A fallible mapping emits an error union.
//! A typed map or forEach handler must consume it before it can be discarded.
const core = @import("pipe.zig");
const di = @import("di.zig");
const types = @import("utils.zig");
const sources = @import("source.zig");
const linear = @import("transform.zig");
const transform = linear.transform;
const Emit = linear.Emit;
const fork = @import("fork.zig").fork;
const workers = @import("workers.zig");

pub const Pipe = core.Pipe;
pub const pipe = core.pipe;
pub const Step = core.Step;
pub const Cancellation = core.Cancellation;
pub const Resource = di.Resource;
pub const resource = di.resource;
pub const fromSlice = sources.fromSlice;
pub const fromProducer = sources.fromProducer;

pub fn map(comptime f: anytype) Pipe {
    return transform(struct {
        fn Result(In: type) type {
            const T = di.Output(f, &.{In});
            types.assertHandled(In, types.parameter(f, 1));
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
            comptime types.assertHandled(@TypeOf(item), types.parameter(predicate, 1));
            const keep = env.call(predicate, .{item});
            comptime types.assertPredicate("filter", @TypeOf(keep));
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

fn effect(comptime name: []const u8, env: anytype, comptime f: anytype, item: anytype) void {
    comptime types.assertHandled(@TypeOf(item), types.parameter(f, 1));
    comptime types.assertEffect(name, di.Output(f, &.{@TypeOf(item)}));
    env.call(f, .{item});
}

pub fn drain() Pipe {
    return transform(struct {
        pub fn apply(_: *@This(), _: anytype, item: anytype) void {
            comptime types.assertHandled(@TypeOf(item), null);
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
            comptime types.assertHandled(@TypeOf(item), null);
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
            comptime types.assertHandled(@TypeOf(item), types.parameter(predicate, 1));
            const keep = env.call(predicate, .{item});
            comptime types.assertPredicate("takeWhile", @TypeOf(keep));
            self.done = !keep;
            return if (keep) .{ .one = item } else .stop;
        }
    }).withMetadata("name", "takeWhile");
}

pub fn skip(comptime n: usize) Pipe {
    return transform(struct {
        left: usize = n,

        fn Result(In: type) type {
            types.assertHandled(In, null);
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
        pub fn apply(_: *@This(), _: anytype, items: anytype) linear.Many(@TypeOf(items)) {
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
    const A = types.Accumulator(name, seed, f);
    return transform(struct {
        acc: A,

        pub fn init(env: anytype) @This() {
            return .{ .acc = if (@TypeOf(seed) == type) env.get(seed) else seed };
        }

        pub fn apply(self: *@This(), env: anytype, item: anytype) Emit(A) {
            comptime types.assertHandled(@TypeOf(item), types.parameter(f, 1));
            const next = env.call(f, .{ self.acc, item });
            comptime types.assertReducer(name, A, @TypeOf(next));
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
    return fork(.branch, paths);
}

pub fn route(comptime cases: anytype) Pipe {
    return fork(.route, cases);
}

/// A bounded queue. The remaining pipe runs on its single worker.
pub fn queue(comptime capacity: usize) Pipe {
    if (capacity == 0) @compileError("queue needs a positive capacity");
    return workers.worker(capacity, 1, null).withMetadata("name", "queue");
}

/// Each worker has its own synchronous pipe. Output is serialized, in completion order.
pub fn concurrent(comptime n: usize, comptime ops: anytype) Pipe {
    if (n == 0) @compileError("concurrent needs a positive worker count");
    const child = if (types.isTuple(@TypeOf(ops))) core.pipe(ops) else ops;
    if (child.implementation.parallel) @compileError("concurrent expects synchronous workers");
    return workers.worker(n, n, child).withMetadata("name", "concurrent");
}
