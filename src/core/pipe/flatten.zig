const assert = @import("../assert.zig");
const Flow = @import("../pipe.zig").Flow;

pub fn Flatten(In: type) type {
    return struct {
        pub const Output: ?type = assert.element(In);

        pub fn push(_: *@This(), items: In, down: anytype) Flow {
            for (items) |item| {
                if (down.push(item) == .done) return .done;
            }
            return .more;
        }

        pub fn close(_: *@This(), _: Flow, _: anytype) void {}
    };
}
