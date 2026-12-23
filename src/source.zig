//! A source declares Item and run(deps..., self, out). Return normally to end
//! the stream or push .end explicitly. Stop when out.stopped() is true.
const std = @import("std");

pub fn fromSlice(items: anytype) Slice(std.meta.Elem(@TypeOf(items))) {
    return .{ .items = items };
}

pub fn Slice(T: type) type {
    return struct {
        pub const Item = T;
        items: []const T,

        pub fn run(self: *const @This(), out: anytype) !void {
            var i: usize = 0;
            while (!out.stopped() and i < self.items.len) : (i += 1) {
                out.push(.{ .item = self.items[i] });
            }
        }
    };
}

/// Leading parameters are dependencies. The last parameter is the output.
pub fn fromProducer(T: type, comptime f: anytype) Producer(T, f) {
    return .{};
}

pub fn Producer(T: type, comptime f: anytype) type {
    return struct {
        pub const Item = T;
        pub const run = f;
    };
}
