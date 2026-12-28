const core = @import("../core.zig");

pub fn forEach(comptime f: anytype) type {
    const Callback = core.Bound(f, 1);
    return core.Stream(struct {
        callback: Callback,

        pub fn push(ctx: anytype, item: anytype) core.Flow {
            comptime core.assert.handled(@TypeOf(item), Callback.inputs[0]);
            _ = @as(void, ctx.state.callback.call(.{item}));
            return .more;
        }
    });
}

/// Consume every item for upstream effects. Handle error items explicitly first.
pub fn drain() type {
    return forEach(discard);
}

fn discard(_: anytype) void {}
