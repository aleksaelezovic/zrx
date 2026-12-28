const core = @import("../core.zig");
const assert = core.assert;

/// Forward at most n items. With n == 0 the first push signals done,
/// so the source and any earlier stages may already have done work.
pub fn take(comptime n: usize) type {
    return core.Stream(struct {
        remaining: usize = n,

        pub fn push(ctx: anytype, item: anytype) core.Flow {
            comptime assert.handled(@TypeOf(item), null);
            if (ctx.state.remaining == 0) return .done;
            ctx.state.remaining -= 1;
            const flow = ctx.dest.push(item);
            return if (ctx.state.remaining == 0) .done else flow;
        }
    });
}

/// Drop the first n items reaching this stage, then pass through the rest.
pub fn skip(comptime n: usize) type {
    return core.Stream(struct {
        remaining: usize = n,

        pub fn push(ctx: anytype, item: anytype) core.Flow {
            comptime assert.handled(@TypeOf(item), null);
            const skipping = ctx.state.remaining != 0;
            ctx.state.remaining -|= 1;
            return if (skipping) .more else ctx.dest.push(item);
        }
    });
}

/// Stop on the first false result. The predicate sees that item once,
/// and the downstream pipe receives only the preceding items.
pub fn takeWhile(comptime f: anytype) type {
    const Predicate = core.Bound(f, 1);

    return core.Stream(struct {
        predicate: Predicate,

        pub fn push(ctx: anytype, item: anytype) core.Flow {
            comptime assert.handled(@TypeOf(item), Predicate.inputs[0]);
            return if (ctx.state.predicate.call(.{item})) ctx.dest.push(item) else .done;
        }
    });
}

/// Drop the matching prefix. Forward the first non-match and all later
/// items without calling the predicate again.
pub fn skipWhile(comptime f: anytype) type {
    const Predicate = core.Bound(f, 1);

    return core.Stream(struct {
        predicate: Predicate,
        skipping: bool = true,

        pub fn push(ctx: anytype, item: anytype) core.Flow {
            comptime assert.handled(@TypeOf(item), Predicate.inputs[0]);
            if (ctx.state.skipping) ctx.state.skipping = ctx.state.predicate.call(.{item});
            return if (ctx.state.skipping) .more else ctx.dest.push(item);
        }
    });
}
