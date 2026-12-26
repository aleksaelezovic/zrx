const types = @import("../types.zig");
const di = @import("../di.zig");
const assert = @import("../assert.zig");
const pipes = @import("../pipe.zig");
const Operator = pipes.Operator;
const Pipe = pipes.Pipe;
const ReceiverOf = pipes.ReceiverOf;
const Flow = pipes.Flow;

/// A handler applies each item and may flush one final result on deinit.
/// For a flush-only emitter, apply returns void.
/// Returning .last or .end from apply suppresses a later flush.
pub fn transform(H: type) Operator {
    comptime assert.transform(H);

    return .{ .transform = H };
}

pub fn Transform(In: type, H: type, Scope: type, Downstream: type) type {
    const h: *H = undefined;
    const Apply = @TypeOf(h.apply(@as(In, undefined)));
    const Flush = if (@hasDecl(H, "flush")) @TypeOf(h.flush()) else void;
    const track = Apply != void and Flush != void;

    return Pipe(In, Scope, Downstream, struct {
        const Self = @This();
        pub const Out = types.Output(Apply, Flush);
        const Receiver = ReceiverOf(Out, Downstream);

        handler: H,
        stopped: if (track) bool else void = if (track) false else {},

        pub fn init(scope: Scope.Ref) Self {
            return .{ .handler = di.bind(scope, H) };
        }

        pub fn push(self: *Self, item: In, recv: Receiver) Flow {
            if (track and self.stopped) return .done;
            const flow = emit(recv, self.handler.apply(item));
            if (track and flow == .done) self.stopped = true;
            return flow;
        }

        inline fn emit(recv: Receiver, result: anytype) Flow {
            if (@TypeOf(result) == void) return .more;
            return switch (result) {
                .skip => .more,
                .one => |x| recv.push(x),
                .last => |x| {
                    _ = recv.push(x);
                    return .done;
                },
                .end => .done,
            };
        }

        pub fn flush(self: *Self, recv: Receiver) void {
            if (@hasDecl(H, "flush") and !(track and self.stopped))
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
