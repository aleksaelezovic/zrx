//! Export `pub const main = z.main(app, source);`, call `try z.run(app, source)`
//! with runtime inputs, or push items manually.
//!
//!     var stream: app.Stream(Item) = .empty;
//!     var input = try stream.init();
//!     defer input.deinit();
//!     for (items) |item| if (input.push(item) == .done) break;
//!
//! Read a file with the same reader type regardless of buffer size.
//! The handler accepts `error{ ReadFailed, StreamTooLong }!z.Line(4096)`.
//!
//!     const Log = struct {};
//!     const app = z.provide(z.forEach(onLine), .{
//!         z.process.init, z.process.io,
//!         z.file(Log, "./access.log"), z.reader(z.File(Log), 8192),
//!     });
//!     pub const main = z.main(app, z.lines(z.Reader(Log), 4096));
const assert = @import("core/assert.zig");
const pipes = @import("core/pipe.zig");
const di = @import("core/di.zig");
const source = @import("core/source.zig");
const io = @import("ext/io.zig");

pub const Flow = pipes.Flow;
pub const Operator = pipes.Operator;
pub const Emit = pipes.Emit;
pub const process = @import("process.zig");
pub const main = process.main;
pub const run = pipes.run;
pub const Bound = di.Bound;
pub const resource = di.resource;
pub const value = di.value;

pub const transform = pipes.transform;
pub const flatten = pipes.flatten;
pub const pipe = pipes.sequence;
pub const provide = pipes.provide;
pub const using = pipes.using;

pub const fromValue = source.fromValue;
pub const fromSlice = source.fromSlice;
pub const range = source.range;
pub const fromIterator = source.fromIterator;
pub const concat = source.concat;
pub const File = io.File;
pub const file = io.file;
pub const stdin = io.stdin;
pub const Reader = io.Reader;
pub const reader = io.reader;
pub const Line = io.Line;
pub const lines = io.lines;
pub const lineViews = io.lineViews;

pub fn map(comptime f: anytype) Operator {
    const Callback = Bound(f, 1);

    return transform(struct {
        const Self = @This();

        callback: Callback,

        pub fn apply(self: *Self, item: anytype) Emit(Callback.Result(&.{@TypeOf(item)})) {
            comptime {
                assert.handled(@TypeOf(item), Callback.inputs[0]);
                assert.mapResult(Callback.Result(&.{@TypeOf(item)}));
            }

            return .{ .one = self.callback.call(.{item}) };
        }
    });
}

pub fn filter(comptime f: anytype) Operator {
    const Predicate = Bound(f, 1);

    return transform(struct {
        const Self = @This();

        predicate: Predicate,

        pub fn apply(self: *Self, item: anytype) Emit(@TypeOf(item)) {
            comptime assert.handled(@TypeOf(item), Predicate.inputs[0]);

            return if (self.predicate.call(.{item})) .{ .one = item } else .skip;
        }
    });
}

pub fn take(comptime n: usize) Operator {
    return transform(struct {
        const Self = @This();

        remaining: usize = n,

        pub fn apply(self: *Self, item: anytype) Emit(@TypeOf(item)) {
            comptime assert.handled(@TypeOf(item), null);

            if (self.remaining == 0) return .end;
            self.remaining -= 1;
            return if (self.remaining == 0) .{ .last = item } else .{ .one = item };
        }
    });
}

pub fn fold(comptime seed: anytype, comptime f: anytype) Operator {
    const Reducer = Bound(f, 2);
    const Accumulator, const Input = Reducer.inputs;
    const State = Accumulator orelse @TypeOf(seed);
    comptime assert.foldState(State);

    return transform(struct {
        const Self = @This();

        reducer: Reducer,
        value: State = seed,

        pub fn apply(self: *Self, item: anytype) void {
            comptime {
                assert.handled(@TypeOf(item), Input);
                assert.foldResult(State, Reducer.Result(&.{ State, @TypeOf(item) }));
            }

            self.value = self.reducer.call(.{ self.value, item });
        }

        pub fn flush(self: *Self) Emit(State) {
            return .{ .one = self.value };
        }
    });
}

pub fn forEach(comptime f: anytype) Operator {
    const Callback = Bound(f, 1);

    return transform(struct {
        const Self = @This();

        callback: Callback,

        pub fn apply(self: *Self, item: anytype) void {
            comptime assert.handled(@TypeOf(item), Callback.inputs[0]);

            return self.callback.call(.{item});
        }
    });
}
