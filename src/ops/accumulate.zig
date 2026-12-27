const core = @import("../core.zig");
const assert = core.assert;

/// Emit the final state once, including the seed on empty input.
/// Any borrows stored in the state must remain valid through the final flush.
pub fn fold(comptime seed: anytype, comptime f: anytype) core.Operator {
    const Acc = Accumulator(@src().fn_name, seed, f);

    return core.transform(struct {
        const Self = @This();

        reducer: Acc.Reducer,
        state: Acc = .{},

        pub fn apply(self: *Self, item: anytype) void {
            self.state.update(&self.reducer, item);
        }

        pub fn flush(self: *Self) core.Emit(Acc.State) {
            return .{ .one = self.state.value };
        }
    });
}

/// Emit each updated state, starting with the result of the first item.
/// Copy borrowed input if its storage may be reused before the next update.
pub fn scan(comptime seed: anytype, comptime f: anytype) core.Operator {
    const Acc = Accumulator(@src().fn_name, seed, f);

    return core.transform(struct {
        const Self = @This();

        reducer: Acc.Reducer,
        state: Acc = .{},

        pub fn apply(self: *Self, item: anytype) core.Emit(Acc.State) {
            self.state.update(&self.reducer, item);
            return .{ .one = self.state.value };
        }
    });
}

// DI binds the handler's reducer. Keep the seed inside ordinary state so
// even a Bound value supplied as data retains its original dependencies.
fn Accumulator(comptime name: []const u8, comptime seed: anytype, comptime f: anytype) type {
    const Acc = struct {
        const Reducer = core.Bound(f, 2);
        const State = Reducer.inputs[0] orelse @TypeOf(seed);

        value: State = seed,

        inline fn update(self: *@This(), reducer: *const Reducer, item: anytype) void {
            comptime assert.handled(@TypeOf(item), Reducer.inputs[1]);
            const next = reducer.call(.{ self.value, item });
            // Assignment alone would silently widen a narrower result.
            if (@TypeOf(next) != State)
                @compileError(name ++ " expects a reducer that returns its state, a " ++
                    @typeName(State) ++ ", found one that returns " ++ @typeName(@TypeOf(next)));
            self.value = next;
        }
    };
    if (Acc.State == comptime_int or Acc.State == comptime_float)
        @compileError(name ++ " cannot tell the type of its state: write the seed as @as(T, seed)");
    return Acc;
}
