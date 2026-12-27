const core = @import("../core.zig");
const assert = core.assert;

/// Forward at most n items. With n == 0 the first push signals done,
/// so the source and any earlier stages may already have done work.
pub fn take(comptime n: usize) core.Operator {
    return core.transform(struct {
        const Self = @This();

        remaining: usize = n,

        pub fn apply(self: *Self, item: anytype) core.Emit(@TypeOf(item)) {
            comptime assert.handled(@TypeOf(item), null);

            if (self.remaining == 0) return .end;
            self.remaining -= 1;
            return if (self.remaining == 0) .{ .last = item } else .{ .one = item };
        }
    });
}

/// Drop the first n items reaching this stage, then pass through the rest.
pub fn skip(comptime n: usize) core.Operator {
    return core.transform(struct {
        const Self = @This();

        remaining: usize = n,

        pub fn apply(self: *Self, item: anytype) core.Emit(@TypeOf(item)) {
            comptime assert.handled(@TypeOf(item), null);

            const skipping = self.remaining != 0;
            self.remaining -|= 1;
            return if (skipping) .skip else .{ .one = item };
        }
    });
}

/// Stop on the first false result. The predicate sees that item once,
/// and the downstream pipe receives only the preceding items.
pub fn takeWhile(comptime f: anytype) core.Operator {
    const Predicate = core.Bound(f, 1);

    return core.transform(struct {
        const Self = @This();

        predicate: Predicate,

        pub fn apply(self: *Self, item: anytype) core.Emit(@TypeOf(item)) {
            comptime assert.handled(@TypeOf(item), Predicate.inputs[0]);

            return if (self.predicate.call(.{item})) .{ .one = item } else .end;
        }
    });
}

/// Drop the matching prefix. Forward the first non-match and all later
/// items without calling the predicate again.
pub fn skipWhile(comptime f: anytype) core.Operator {
    const Predicate = core.Bound(f, 1);

    return core.transform(struct {
        const Self = @This();

        predicate: Predicate,
        skipping: bool = true,

        pub fn apply(self: *Self, item: anytype) core.Emit(@TypeOf(item)) {
            comptime assert.handled(@TypeOf(item), Predicate.inputs[0]);

            if (self.skipping) self.skipping = self.predicate.call(.{item});
            return if (self.skipping) .skip else .{ .one = item };
        }
    });
}
