const pipes = @import("pipe.zig");
const Pipe = pipes.Pipe;

pub fn normalize(comptime ops: anytype) []const Pipe {
    var children: [ops.len]Pipe = undefined;
    inline for (ops, 0..) |op, i| children[i] = asPipe(op);
    const result = children;
    return &result;
}

pub fn asPipe(comptime op: anytype) Pipe {
    return if (@TypeOf(op) == Pipe) op else pipes.pipe(op);
}

// A sequence stores its output in its last stage, provide in its child.
pub fn out(T: type, instance: anytype) *T {
    if (@hasField(@TypeOf(instance.*), "out")) return &instance.out;
    return instance.outPtr();
}

// A branch or route can move after init. Only borrow its address during a call.
pub fn initChildren(Children: type, scope: anytype) !Children {
    var children: Children = undefined;
    inline for (&children, 0..) |*child, i| {
        child.* = @TypeOf(child.*).init(scope, undefined) catch |err| {
            releaseChildren(&children, i);
            return err;
        };
    }
    return children;
}

pub fn releaseChildren(children: anytype, comptime count: usize) void {
    inline for (0..count) |i| children[count - 1 - i].release();
}
