const std = @import("std");
const Bound = @import("di.zig").Bound;

// A source can request dependencies before its two ordinary arguments, self and recv.
pub fn run(input: anytype, scope: anytype, recv: anytype) void {
    const Source = @TypeOf(input);
    const Run = Bound(Source.run, 2);
    const produce: Run = .init(scope);
    var source = input;
    const source_arg = if (Run.inputs[0] == Source) source else &source;
    if (Run.Result(&.{ @TypeOf(source_arg), @TypeOf(recv) }) != void)
        @compileError("source run must return void: push errors as items through recv.push");
    produce.call(.{ source_arg, recv });
}

pub fn fromSlice(items: anytype) Slice(std.meta.Elem(@TypeOf(items))) {
    return .{ .items = items };
}

fn Slice(T: type) type {
    return struct {
        const Self = @This();
        pub const Item = T;
        items: []const T,

        pub fn run(self: Self, recv: anytype) void {
            for (self.items) |item| {
                if (recv.push(item) == .done) break;
            }
        }
    };
}
