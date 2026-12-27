const core = @import("../core.zig");
const assert = @import("../core/assert.zig");

pub fn fold(comptime seed: anytype, comptime f: anytype) core.Operator {
    const Reducer = core.Bound(f, 2);
    const Accumulator, const Input = Reducer.inputs;
    const State = Accumulator orelse @TypeOf(seed);
    comptime assert.foldState(State);

    return core.transform(struct {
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

        pub fn flush(self: *Self) core.Emit(State) {
            return .{ .one = self.value };
        }
    });
}
