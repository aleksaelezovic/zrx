//! A source declares Item and run(out). Return normally to end the stream,
//! or include .done with the last item. Stop when push answers .done.
const std = @import("std");
const Step = @import("pipe.zig").Step;

pub fn fromSlice(items: anytype) Slice(std.meta.Elem(@TypeOf(items))) {
    return .{ .items = items };
}

fn Slice(T: type) type {
    return struct {
        pub const Item = T;
        items: []const T,

        pub fn run(self: *const @This(), out: anytype) !void {
            for (self.items) |item| {
                const input = Step(T){ .item = item };
                // A slice element is always present. Without this assertion LLVM
                // emits a redundant null check for each row passed to flatten.
                std.debug.assert(input.item != null);
                if (try out.push(input) == .done) return;
            }
        }
    };
}

/// Leading parameters are dependencies. The last parameter is the output.
pub fn fromProducer(T: type, comptime f: anytype) Producer(T, f) {
    return .{};
}

fn Producer(T: type, comptime f: anytype) type {
    return struct {
        pub const Item = T;

        pub fn run(_: *const @This(), out: anytype) !void {
            return out.env.call(f, .{out});
        }
    };
}
