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
