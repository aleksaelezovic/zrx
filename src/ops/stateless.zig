const core = @import("../core.zig");
const assert = @import("../core/assert.zig");

pub fn map(comptime f: anytype) core.Operator {
    const Callback = core.Bound(f, 1);

    return core.transform(struct {
        const Self = @This();

        callback: Callback,

        pub fn apply(self: *Self, item: anytype) core.Emit(Callback.Result(&.{@TypeOf(item)})) {
            comptime {
                assert.handled(@TypeOf(item), Callback.inputs[0]);
                assert.mapResult(Callback.Result(&.{@TypeOf(item)}));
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
