const core = @import("../core.zig");
const assert = core.assert;
const buffer = @import("buffer.zig");
const types = @import("../core/types.zig");

pub fn map(comptime f: anytype) type {
    const Callback = core.Bound(f, 1);
    return core.Stream(struct {
        callback: Callback,

        pub inline fn push(ctx: anytype, item: anytype) core.Flow {
            comptime assert.handled(@TypeOf(item), Callback.inputs[0]);
            const mapped = ctx.state.callback.call(.{item});
            if (@TypeOf(mapped) == void) @compileError("map expects a handler that returns a value: use forEach for an effect");
            return ctx.dest.push(mapped);
        }
    });
}

pub fn filter(comptime f: anytype) type {
    const Predicate = core.Bound(f, 1);
    return core.Stream(struct {
        predicate: Predicate,

        pub fn push(ctx: anytype, item: anytype) core.Flow {
            comptime assert.handled(@TypeOf(item), Predicate.inputs[0]);
            return if (ctx.state.predicate.call(.{item})) ctx.dest.push(item) else .more;
        }
    });
}

/// Emit present values, preserving an enclosing error union.
pub fn filterMap(comptime f: anytype) type {
    const Callback = core.Bound(f, 1);
    return core.Stream(struct {
        callback: Callback,

        pub fn push(ctx: anytype, item: anytype) core.Flow {
            comptime assert.handled(@TypeOf(item), Callback.inputs[0]);
            const result = ctx.state.callback.call(.{item});
            const T = types.OptionalItem("filterMap handler", @TypeOf(result));
            if (comptime types.isFallible(@TypeOf(result))) {
                const maybe = result catch |err| return ctx.dest.push(@as(T, err));
                return ctx.dest.push(@as(T, maybe orelse return .more));
            }
            return ctx.dest.push(result orelse return .more);
        }
    });
}

/// Run the effect before forwarding the original item.
pub fn tap(comptime f: anytype) type {
    const Callback = core.Bound(f, 1);
    return core.Stream(struct {
        callback: Callback,

        pub fn push(ctx: anytype, item: anytype) core.Flow {
            comptime assert.handled(@TypeOf(item), Callback.inputs[0]);
            ctx.state.callback.call(.{item});
            return ctx.dest.push(item);
        }
    });
}

pub fn flatMap(comptime f: anytype) type {
    return core.pipe(.{ map(f), flatten() });
}

/// Borrow slices and array pointers for this push. Arrays and batches travel by value.
pub fn flatten() type {
    return core.Stream(struct {
        pub fn push(ctx: anytype, items: anytype) core.Flow {
            const In = @TypeOf(items);
            if (comptime !buffer.isBatch(In) and types.Element(In) == null) @compileError("flatten expects a slice, array or Batch, found " ++ @typeName(In));
            for (if (comptime buffer.isBatch(In)) items.slice() else items) |item| {
                if (@as(core.Flow, ctx.dest.push(item)) == .done) return .done;
            }
            return .more;
        }
    });
}
