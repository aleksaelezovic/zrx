const assert = @import("../assert.zig");
const pipes = @import("../pipe.zig");
const Pipe = pipes.Pipe;
const Flow = pipes.Flow;

/// A handler applies each item and may flush one final result on deinit.
/// For a flush-only emitter, apply returns void.
/// Returning .last or .end from apply suppresses a later flush.
pub fn transform(H: type) Pipe {
    comptime assert.transform(H);

    return .{ .transform = H };
}

pub fn Transform(In: type, H: type, Out: type) type {
    const h: *H = undefined;
    const Apply = @TypeOf(h.apply(@as(In, undefined)));
    const Flush = if (@hasDecl(H, "flush")) @TypeOf(h.flush()) else void;
    const ItemOut = assert.output(Apply, Flush);
    const track = Apply != void and Flush != void;

    return struct {
        pub const Output = ItemOut;

        handler: H,
        out: Out,
        stopped: if (track) bool else void = if (track) false else {},

        pub fn init(scope: anytype, out: Out) !@This() {
            return .{ .handler = scope.bind(H), .out = out };
        }

        pub fn push(self: *@This(), item: In) !Flow {
            if (track and self.stopped) return .done;
            const flow = try self.emit(self.handler.apply(item));
            if (track and flow == .done) self.stopped = true;
            return flow;
        }

        pub fn flush(self: *@This(), allow: bool) !void {
            if (!@hasDecl(H, "flush")) return;
            if (Output != null and (!allow or (track and self.stopped))) return;
            _ = try self.emit(self.handler.flush());
        }

        inline fn emit(self: *@This(), result: anytype) !Flow {
            if (@TypeOf(result) == void) return .more;
            return switch (result) {
                .skip => .more,
                .one => |x| self.out.push(x),
                .last => |x| {
                    _ = try self.out.push(x);
                    return .done;
                },
                .end => .done,
            };
        }

        pub fn deinit(self: *@This()) !void {
            try self.flush(true);
        }

        pub fn release(_: *@This()) void {}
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
