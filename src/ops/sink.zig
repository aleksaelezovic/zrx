const core = @import("../core.zig");
const assert = core.assert;

pub fn forEach(comptime f: anytype) core.Operator {
    const Callback = core.Bound(f, 1);

    return core.transform(struct {
        const Self = @This();

        callback: Callback,

        pub fn apply(self: *Self, item: anytype) void {
            comptime assert.handled(@TypeOf(item), Callback.inputs[0]);

            return self.callback.call(.{item});
        }
    });
}

/// Consume every item for upstream effects. Handle error items explicitly first.
pub fn drain() core.Operator {
    return forEach(discard);
}

fn discard(_: anytype) void {}
