const assert = @import("../assert.zig");
const pipes = @import("../pipe.zig");
const Pipe = pipes.Pipe;
const Flow = pipes.Flow;

/// A handler applies each item and may flush one final result at close.
/// Returning .last or .end from apply suppresses a later flush.
pub fn transform(H: type) Pipe {
    comptime assert.transform(H);

    return .{ .transform = H };
}

pub fn Transform(In: type, H: type) type {
    const h: *H = undefined;
    const Apply = @TypeOf(h.apply(@as(In, undefined)));
    const Flush = if (@hasDecl(H, "flush")) @TypeOf(h.flush()) else void;
    const Out = assert.output(Apply, Flush);

    return struct {
        pub const Output = Out;

        handler: H,

        pub fn init(di: anytype) @This() {
            return .{ .handler = di.bind(H) };
        }

        pub fn push(self: *@This(), item: In, down: anytype) Flow {
            return emit(self.handler.apply(item), down);
        }

        pub fn close(self: *@This(), input: Flow, down: anytype) void {
            if (!@hasDecl(H, "flush")) return;
            // A stopped emitter has no final value. A sink still flushes.
            if (Out != null and (@TypeOf(down) == pipes.End or input == .done)) return;
            _ = emit(self.handler.flush(), down);
        }
    };
}

fn emit(result: anytype, down: anytype) Flow {
    if (@TypeOf(result) == void) return .more;
    return switch (result) {
        .skip => .more,
        .one => |x| down.push(x),
        .last => |x| {
            _ = down.push(x);
            return .done;
        },
        .end => .done,
    };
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
