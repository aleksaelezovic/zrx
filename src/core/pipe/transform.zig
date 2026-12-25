const assert = @import("../assert.zig");
const pipes = @import("../pipe.zig");
const Flow = pipes.Flow;

pub fn Transform(In: type, H: type) type {
    const h: *H = undefined;
    const Apply = @TypeOf(h.apply(@as(In, undefined)));
    const Finish = if (@hasDecl(H, "finish")) @TypeOf(h.finish()) else void;
    const Out = assert.output(Apply, Finish);

    return struct {
        pub const Output = Out;
        pub const has_children = false;

        handler: H = .{},

        pub fn push(self: *@This(), item: In, down: anytype) Flow {
            return emit(self.handler.apply(item), down);
        }

        pub fn finish(self: *@This(), down: anytype) void {
            if (!@hasDecl(H, "finish")) return;
            if (Out != null and @TypeOf(down) == pipes.End) return;
            _ = emit(self.handler.finish(), down);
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
