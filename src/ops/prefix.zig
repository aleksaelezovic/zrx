const core = @import("../core.zig");
const assert = @import("../core/assert.zig");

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
