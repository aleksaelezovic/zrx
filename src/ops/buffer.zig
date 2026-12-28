const std = @import("std");
const core = @import("../core.zig");
const map = @import("item.zig").map;

/// A batch owns its inline storage. Only the first len items are valid.
/// slice() borrows them from this particular value. Never return that slice
/// from a callback taking the batch by value. Use flatten() to emit its items.
pub fn Batch(T: type, comptime capacity: usize) type {
    return struct {
        pub const Item = T;
        pub const Capacity = capacity;

        items: [capacity]T,
        len: usize,

        pub fn slice(self: *const @This()) []const T {
            return self.items[0..self.len];
        }
    };
}

/// Match the exact Batch type, including its capacity.
pub fn isBatch(In: type) bool {
    return @typeInfo(In) == .@"struct" and @hasDecl(In, "Item") and @hasDecl(In, "Capacity") and
        @TypeOf(In.Item) == type and @TypeOf(In.Capacity) == usize and In == Batch(In.Item, In.Capacity);
}

/// Emit each full Batch(T, n) and flush a nonempty remainder on close.
/// Pointers and slices still refer to the original storage. Copy reusable
/// views before batching them. For example, use lines() instead of lineViews()
/// and handle errors before collecting the owned lines.
pub fn batch(T: type, comptime n: usize) type {
    if (n == 0) @compileError("batch size must be at least 1");
    core.assert.handled(T, null);
    if (n == 1) return map(struct {
        fn singleton(item: T) Batch(T, 1) {
            return .{ .items = .{item}, .len = 1 };
        }
    }.singleton);
    return core.Stream(struct {
        items: [n]T = undefined,
        len: std.math.IntFittingRange(0, n) = 0,

        pub fn push(ctx: anytype, item: T) core.Flow {
            // Constant indices let LLVM keep small batches in registers.
            if (n <= 4) {
                inline for (0..n) |i| if (ctx.state.len == i) return append(ctx, i, item);
                unreachable;
            }
            return append(ctx, ctx.state.len, item);
        }

        inline fn append(ctx: anytype, i: usize, item: T) core.Flow {
            ctx.state.items[i] = item;
            if (i + 1 < n) {
                ctx.state.len = @intCast(i + 1);
                return .more;
            }
            ctx.state.len = 0;
            return ctx.dest.push(Batch(T, n){ .items = ctx.state.items, .len = n });
        }

        pub fn flush(ctx: anytype) void {
            if (ctx.state.len != 0) _ = ctx.dest.push(Batch(T, n){ .items = ctx.state.items, .len = ctx.state.len });
        }
    });
}
