const core = @import("../core.zig");
const assert = core.assert;

pub fn map(comptime f: anytype) core.Operator {
    const Callback = core.Bound(f, 1);

    return core.transform(struct {
        const Self = @This();

        callback: Callback,

        pub fn apply(self: *Self, item: anytype) core.Emit(Callback.Result(&.{@TypeOf(item)})) {
            comptime {
                assert.handled(@TypeOf(item), Callback.inputs[0]);
                if (Callback.Result(&.{@TypeOf(item)}) == void)
                    @compileError("map expects a handler that returns a value: use forEach for an effect");
            }

            return .{ .one = self.callback.call(.{item}) };
        }
    });
}

pub fn filter(comptime f: anytype) core.Operator {
    const Predicate = core.Bound(f, 1);

    return core.transform(struct {
        const Self = @This();

        predicate: Predicate,

        pub fn apply(self: *Self, item: anytype) core.Emit(@TypeOf(item)) {
            comptime assert.handled(@TypeOf(item), Predicate.inputs[0]);

            return if (self.predicate.call(.{item})) .{ .one = item } else .skip;
        }
    });
}

/// Run a void handler before forwarding the original item. For pointers
/// and slices, downstream sees any changes to the referenced data.
pub fn tap(comptime f: anytype) core.Operator {
    const Callback = core.Bound(f, 1);

    return core.transform(struct {
        const Self = @This();

        callback: Callback,

        pub fn apply(self: *Self, item: anytype) core.Emit(@TypeOf(item)) {
            comptime assert.handled(@TypeOf(item), Callback.inputs[0]);

            self.callback.call(.{item});
            return .{ .one = item };
        }
    });
}
