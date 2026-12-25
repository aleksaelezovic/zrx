const assert = @import("../assert.zig");
const pipes = @import("../pipe.zig");
const Pipe = pipes.Pipe;
const Flow = pipes.Flow;

pub fn flatten() Pipe {
    return .flatten;
}

pub fn Flatten(In: type, Out: type) type {
    return struct {
        pub const Output: ?type = assert.element(In);

        out: Out,

        pub fn init(_: anytype, out: Out) !@This() {
            return .{ .out = out };
        }

        pub fn push(self: *@This(), items: In) !Flow {
            for (items) |item| {
                if (try self.out.push(item) == .done) return .done;
            }
            return .more;
        }

        pub fn flush(_: *@This(), _: bool) !void {}
        pub fn deinit(_: *@This()) !void {}
        pub fn release(_: *@This()) void {}
    };
}
