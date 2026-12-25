const assert = @import("../assert.zig");
const Flow = @import("../pipe.zig").Flow;

pub fn Flatten(In: type) type {
    return struct {
        pub const Output: ?type = assert.element(In);
        pub const has_children = false;

        pub fn push(_: *@This(), items: In, down: anytype) Flow {
            for (items) |item| {
                if (down.push(item) == .done) return .done;
            }
            return .more;
        }

        pub fn finish(_: *@This(), _: anytype) void {}
    };
}
