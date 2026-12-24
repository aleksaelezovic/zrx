//! Synchronous, typed push streams.
const core = @import("core.zig");
const check = @import("core/check.zig");

pub const Pipe = core.Pipe;
pub const Flow = core.Flow;
pub const Emit = core.Emit;
pub const run = core.run;
pub const pipe = core.pipe;
pub const transform = core.transform;
pub const fromSlice = core.fromSlice;

pub fn map(comptime f: anytype) Pipe {
    comptime check.handler(f, 1);
    return transform(struct {
        pub fn apply(_: *@This(), item: anytype) Emit(@TypeOf(f(item))) {
            comptime check.input(f, @TypeOf(item));
            if (@TypeOf(f(item)) == void)
                @compileError("map expects a handler that returns a value: use forEach for an effect");
            return .{ .one = f(item) };
        }
    });
}

pub fn filter(comptime predicate: anytype) Pipe {
    comptime check.handler(predicate, 1);
    return transform(struct {
        pub fn apply(_: *@This(), item: anytype) Emit(@TypeOf(item)) {
            comptime check.input(predicate, @TypeOf(item));
            const keep = predicate(item);
            if (@TypeOf(keep) != bool)
                @compileError("filter expects a predicate that returns bool, found one that returns " ++ @typeName(@TypeOf(keep)));
            return if (keep) .{ .one = item } else .skip;
        }
    });
}

pub fn take(comptime n: usize) Pipe {
    return transform(struct {
        remaining: usize = n,

        pub fn apply(self: *@This(), item: anytype) Emit(@TypeOf(item)) {
            comptime check.handled(@TypeOf(item), null);
            if (self.remaining == 0) return .end;
            self.remaining -= 1;
            return if (self.remaining == 0) .{ .last = item } else .{ .one = item };
        }
    });
}

pub fn fold(comptime seed: anytype, comptime reducer: anytype) Pipe {
    comptime check.handler(reducer, 2);
    const State = @typeInfo(@TypeOf(reducer)).@"fn".param_types[0] orelse @TypeOf(seed);
    if (State == comptime_int or State == comptime_float)
        @compileError("fold cannot tell the type of its state: write the seed as @as(T, seed)");
    return transform(struct {
        value: State = seed,

        pub fn apply(self: *@This(), item: anytype) Emit(State) {
            comptime check.input(reducer, @TypeOf(item));
            const next = reducer(self.value, item);
            if (@TypeOf(next) != State)
                @compileError("fold expects a reducer that returns its state, a " ++ @typeName(State) ++ ", found one that returns " ++ @typeName(@TypeOf(next)));
            self.value = next;
            return .skip;
        }

        pub fn finish(self: *@This()) Emit(State) {
            return .{ .one = self.value };
        }
    });
}

pub fn flatten() Pipe {
    return .flatten;
}

pub fn forEach(comptime f: anytype) Pipe {
    comptime check.handler(f, 1);
    return transform(struct {
        pub fn apply(_: *@This(), item: anytype) void {
            comptime check.input(f, @TypeOf(item));
            if (@TypeOf(f(item)) != void)
                @compileError("forEach expects a handler that returns nothing, found one that returns " ++ @typeName(@TypeOf(f(item))) ++ ": use map to emit it");
            f(item);
        }
    });
}
