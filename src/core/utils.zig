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

pub fn initChildren(Children: type, di: anytype) Children {
    var children: Children = undefined;
    inline for (&children) |*child| child.* = .init(di);
    return children;
}
