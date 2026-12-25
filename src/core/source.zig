const std = @import("std");
const Bound = @import("di.zig").Bound;

// A source can request dependencies before its two ordinary arguments, self and out.
pub fn run(input: anytype, di: anytype, out: anytype) !void {
    const Source = @TypeOf(input);
    const Run = Bound(Source.run, 2);
    const produce: Run = .init(di);
    var source = input;
    const receiver = if (Run.inputs[0] == Source) source else &source;
    const result = produce.call(.{ receiver, out });
    if (@TypeOf(result) != void) try result;
}

pub fn fromSlice(items: anytype) Slice(std.meta.Elem(@TypeOf(items))) {
    return .{ .items = items };
}

fn Slice(T: type) type {
    return struct {
        pub const Item = T;
        items: []const T,

        pub fn run(self: @This(), out: anytype) !void {
            for (self.items) |item| {
                if (try out.push(item) == .done) break;
            }
        }
    };
}
