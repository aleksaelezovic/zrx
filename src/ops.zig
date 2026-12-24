//! Synchronous, typed push streams.
const core = @import("core.zig");
const assert = @import("core/assert.zig");

pub const Pipe = core.Pipe;
pub const Flow = core.Flow;
pub const Emit = core.Emit;
pub const run = core.run;
pub const pipe = core.pipe;
pub const transform = core.transform;
pub const flatten = core.flatten;
pub const fromSlice = core.fromSlice;

pub fn map(comptime f: anytype) Pipe {
    const Input = assert.handler(f, 1)[0];

    return transform(struct {
        pub fn apply(_: *@This(), item: anytype) Emit(@TypeOf(f(item))) {
            comptime {
                assert.handled(@TypeOf(item), Input);
                assert.mapResult(@TypeOf(f(item)));
            }

            return .{ .one = f(item) };
        }
    });
}

pub fn filter(comptime predicate: anytype) Pipe {
    const Input = assert.handler(predicate, 1)[0];

    return transform(struct {
        pub fn apply(_: *@This(), item: anytype) Emit(@TypeOf(item)) {
            comptime assert.handled(@TypeOf(item), Input);

            return if (predicate(item)) .{ .one = item } else .skip;
        }
    });
}

pub fn take(comptime n: usize) Pipe {
    return transform(struct {
        remaining: usize = n,

        pub fn apply(self: *@This(), item: anytype) Emit(@TypeOf(item)) {
            comptime assert.handled(@TypeOf(item), null);

            if (self.remaining == 0) return .end;
            self.remaining -= 1;
            return if (self.remaining == 0) .{ .last = item } else .{ .one = item };
        }
    });
}

pub fn fold(comptime seed: anytype, comptime reducer: anytype) Pipe {
    const Accumulator, const Input = assert.handler(reducer, 2);
    const State = Accumulator orelse @TypeOf(seed);
    comptime assert.foldState(State);

    return transform(struct {
        value: State = seed,

        pub fn apply(self: *@This(), item: anytype) Emit(State) {
            comptime {
                assert.handled(@TypeOf(item), Input);
                assert.foldResult(State, @TypeOf(reducer(self.value, item)));
            }

            self.value = reducer(self.value, item);
            return .skip;
        }

        pub fn finish(self: *@This()) Emit(State) {
            return .{ .one = self.value };
        }
    });
}

pub fn forEach(comptime f: anytype) Pipe {
    const Input = assert.handler(f, 1)[0];

    return transform(struct {
        pub fn apply(_: *@This(), item: anytype) void {
            comptime assert.handled(@TypeOf(item), Input);

            return f(item);
        }
    });
}
