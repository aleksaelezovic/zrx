const std = @import("std");
const assert = @import("assert.zig");
const Flow = @import("pipe.zig").Flow;
const types = @import("types.zig");

// Give mutable sources a fresh cursor on each invocation.
pub inline fn invoke(input: anytype, ctx: anytype) void {
    var source = input;
    assert.sourceResult(@TypeOf(source.run(ctx)));
    source.run(ctx);
}

/// Emit a single value. Give literals a concrete type, e.g. @as(u32, 42).
pub fn fromValue(value: anytype) Value(@TypeOf(value)) {
    return .{ .value = value };
}

fn Value(T: type) type {
    assert.fromValue(T);
    return struct {
        pub const Item = T;
        value: T,

        pub fn run(self: @This(), ctx: anytype) void {
            _ = ctx.push(self.value);
        }
    };
}

/// Borrow a slice or a pointer to an array for the duration of the run.
pub fn fromSlice(items: anytype) Slice(std.meta.Elem(@TypeOf(items))) {
    return .{ .items = items };
}

fn Slice(T: type) type {
    return struct {
        const Self = @This();
        pub const Item = T;
        items: []const T,

        // Inline this loop and invoke together. LLVM can then fuse a
        // filtered take without duplicating the loop for each match.
        pub inline fn run(self: Self, ctx: anytype) void {
            for (self.items) |item| {
                if (ctx.push(item) == .done) break;
            }
        }
    };
}

/// Emit integers from first up to, but excluding, end. Empty if first >= end.
pub fn range(T: type, first: T, end: T) Range(T) {
    return .{ .first = first, .end = end };
}

fn Range(T: type) type {
    const Counter = types.RangeCounter(T);
    return struct {
        pub const Item = T;
        first: T,
        end: T,

        pub fn run(self: *const @This(), ctx: anytype) void {
            var i: Counter = self.first;
            while (i < self.end) : (i += 1) {
                if (ctx.push(@as(Item, @intCast(i))) == .done) return;
            }
        }
    };
}

/// Borrow a mutable iterator. next() returning ?T emits T until null.
/// For E!?T, emit E!T and stop this source after the first error.
/// The caller owns cleanup and can resume the iterator after .done.
pub fn fromIterator(iterator: anytype) Iterator(@TypeOf(iterator)) {
    return .{ .iterator = iterator };
}

fn Iterator(Pointer: type) type {
    assert.iterator(Pointer);
    const Next = @TypeOf(types.sample(Pointer).next());
    const T = types.OptionalItem("iterator next", Next);
    return struct {
        pub const Item = T;
        iterator: Pointer,

        pub fn run(self: @This(), ctx: anytype) void {
            while (true) {
                const result = self.iterator.next();
                const maybe = if (comptime types.isFallible(Next)) result catch |err| {
                    _ = ctx.push(@as(Item, err));
                    return;
                } else result;
                const item = maybe orelse return;
                if (ctx.push(@as(Item, item)) == .done) return;
            }
        }
    };
}

/// Run a nonempty tuple in order, with one scope and a single final flush.
/// Sources must have identical Item types, including any error set.
/// An error item follows ordinary flow. Only .done skips later sources.
pub fn concat(sources: anytype) Concat(SourceTuple(@TypeOf(sources))) {
    @setEvalBranchQuota(types.branch_quota);
    return .{ .sources = sources };
}

// Inferred tuples can encode comptime values in their type. Keep only the
// source types so the same combination can carry different runtime inputs.
fn SourceTuple(T: type) type {
    @setEvalBranchQuota(types.branch_quota);
    const sources = types.tupleFields(T) orelse &.{};
    assert.concat(sources);
    return @Tuple(sources);
}

fn Concat(Sources: type) type {
    const inputs = types.tupleFields(Sources).?;
    return struct {
        pub const Item = inputs[0].Item;
        sources: Sources,

        pub fn run(self: *const @This(), ctx: anytype) void {
            // A source returns void on both exhaustion and early stop.
            const Relay = struct {
                out: @TypeOf(ctx),
                flow: Flow = .more,

                pub fn get(r: *@This(), T: type) T {
                    return r.out.get(T);
                }

                pub fn push(r: *@This(), item: Item) Flow {
                    r.flow = r.out.push(item);
                    return r.flow;
                }
            };

            var relay: Relay = .{ .out = ctx };
            inline for (self.sources) |source| {
                invoke(source, &relay);
                if (relay.flow == .done) return;
            }
        }
    };
}
