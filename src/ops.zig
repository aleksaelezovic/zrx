//! Export `pub const main = z.main(app, source);` or push items manually.
//!
//!     var stream: app.Stream(Item) = .empty;
//!     var input = try stream.init();
//!     defer input.deinit();
//!     for (items) |item| if (input.push(item) == .done) break;
const assert = @import("core/assert.zig");
const pipes = @import("core/pipe.zig");
const di = @import("core/di.zig");
const source = @import("core/source.zig");

pub const Flow = pipes.Flow;
pub const Operator = pipes.Operator;
pub const Emit = pipes.Emit;
pub const process = @import("process.zig");
pub const main = process.main;
pub const Bound = di.Bound;
pub const resource = di.resource;
pub const value = di.value;

pub const transform = pipes.transform;
pub const flatten = pipes.flatten;
pub const pipe = pipes.sequence;
pub const provide = pipes.provide;
pub const using = pipes.using;

pub const fromSlice = source.fromSlice;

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
