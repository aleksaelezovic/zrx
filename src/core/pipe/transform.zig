const types = @import("../types.zig");
const di = @import("../di.zig");
const assert = @import("../assert.zig");
const pipes = @import("../pipe.zig");
const Pipe = pipes.Pipe;
const Operator = pipes.Operator;
const ReceiverOf = pipes.ReceiverOf;
const Flow = pipes.Flow;

/// The required apply(item) and optional flush() each return Emit(T) or void.
/// A void apply consumes the item and continues without emitting. If only
/// flush emits, it determines the output type. If both emit, T must match.
/// A handler with no emitting method is a sink.
/// Returning .last or .end suppresses a later emission. A void flush always runs.
pub fn transform(H: type) Operator {
    @setEvalBranchQuota(types.branch_quota);
    comptime assert.transform(H);
    return .{ .transform = H };
}

pub fn Transform(In: type, H: type, Downstream: type) type {
    const h: *H = undefined;
    const Apply = @TypeOf(h.apply(types.sample(In)));
    const Flush = if (@hasDecl(H, "flush")) @TypeOf(h.flush()) else void;
    // Only a handler that emits at both times can have a pending emission
    // cancelled by its own push. Simple operators carry no extra state.
    const can_cancel = Apply != void and Flush != void;

    return Pipe(In, Downstream, struct {
        const Self = @This();
        pub const Out = types.Output(Apply, Flush);
        const Receiver = ReceiverOf(Out, Downstream);

        handler: H,
        flush_pending: if (can_cancel) bool else void = if (can_cancel) true else {},

        pub fn init(scope: anytype) Self {
            return .{ .handler = di.bind(scope, H) };
        }

        pub inline fn push(self: *Self, item: In, recv: Receiver) Flow {
            const flow = emit(recv, self.handler.apply(item));
            if (can_cancel) self.flush_pending = flow == .more;
            return flow;
        }

        inline fn emit(recv: Receiver, result: anytype) Flow {
            if (@TypeOf(result) == void) return .more;
            return switch (result) {
                .skip => .more,
                .one, .last => |x| {
                    const flow = recv.push(x);
                    return if (result == .last) .done else flow;
                },
                .end => .done,
            };
        }

        pub fn flush(self: *Self, recv: Receiver) void {
            if (@hasDecl(H, "flush") and (!can_cancel or self.flush_pending))
                _ = emit(recv, self.handler.flush());
        }
    });
}

pub fn Emit(T: type) type {
    return union(enum) {
        skip,
        one: T,
        last: T,
        end,

        pub const Item = T;
    };
}
