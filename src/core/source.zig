const std = @import("std");

pub fn fromSlice(items: anytype) Slice(std.meta.Elem(@TypeOf(items))) {
    return .{ .items = items };
}

fn Slice(T: type) type {
    return struct {
        pub const Item = T;
        items: []const T,

        pub fn run(self: @This(), out: anytype) void {
            for (self.items) |item| {
                if (out.push(item) == .done) break;
            }
        }
    };
}
