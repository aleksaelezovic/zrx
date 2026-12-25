const assert = @import("../assert.zig");
const pipes = @import("../pipe.zig");
const Pipe = pipes.Pipe;
const Flow = pipes.Flow;

pub fn flatten() Pipe {
    return .flatten;
}

pub fn Flatten(In: type) type {
    return struct {
        pub const Output: ?type = assert.element(In);

        pub fn init(_: anytype) @This() {
            return .{};
        }

        pub fn push(_: *@This(), items: In, down: anytype) Flow {
            for (items) |item| {
                if (down.push(item) == .done) return .done;
            }
            return .more;
        }

        pub fn close(_: *@This(), _: Flow, _: anytype) void {}
    };
}
