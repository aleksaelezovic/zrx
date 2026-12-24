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
            const items = self.items;
            var i: usize = 0;
            while (!out.stopped() and i < items.len) : (i += 1) {
                send(out, items[i]);
            }
        }

        // Let LLVM inline this call. A direct push in the loop adds a branch
        // for four map/filter pairs on Apple M1 Pro with Zig 0.17.0.
        fn send(out: anytype, item: T) void {
            out.push(.{ .item = item });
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

pub fn produce(ptr: anytype, env: anytype, out: anytype) !void {
    const Source = @TypeOf(ptr.*);
    if (Source == Producer(Source.Item, Source.run)) return env.call(Source.run, .{out});
    const params = @typeInfo(@TypeOf(Source.run)).@"fn".param_types;
    if (params.len < 2) @compileError("source run expects self and out after any dependencies");
    const receiver = if (params[params.len - 2] == Source) ptr.* else ptr;
    try env.call(Source.run, .{ receiver, out });
}
