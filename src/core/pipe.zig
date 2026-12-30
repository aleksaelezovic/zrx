//! A pipe keeps its declared children for inspection. Once the first input
//! is known, every downstream stage can be specialized in sequence.
const di = @import("di.zig");
const streams = @import("stream.zig");

pub fn sequence(comptime ops: anytype) type {
    @setEvalBranchQuota(di.quota);

    comptime {
        if (ops.len == 0)
            @compileError("pipe needs at least one operator");
    }

    var children: [ops.len]type = undefined;
    for (ops, &children) |op, *child| {
        const is_stream = @TypeOf(op) == type and @typeInfo(op) == .@"struct" and @hasDecl(op, "of");
        const is_tuple = @typeInfo(@TypeOf(op)) == .@"struct" and @typeInfo(@TypeOf(op)).@"struct".is_tuple;

        comptime {
            if (!is_stream and !is_tuple)
                @compileError("pipe expects a stream, operator or tuple of operators");
        }

        child.* = if (is_stream) op else sequence(op);
    }
    return streams.genericStream(Sequence, .{ .children = children });
}

fn Sequence(In: type, comptime params: anytype) type {
    const children = params.children;
    const First = children[0].of(In);
    if (children.len == 1) return First.Spec;

    comptime {
        if (First.Output == streams.End)
            @compileError("pipe ends at its sink. Move the next operator before the sink");
    }

    const Rest = Sequence(First.Output, .{ .children = children[1..] });
    return struct {
        const Self = @This();
        pub const Output = Rest.Output;

        first: First.Spec,
        rest: Rest,

        pub fn push(self: *Self, item: In, dest: anytype) streams.Flow {
            var next = streams.initInstance(First.Output, &self.rest, dest);
            return self.first.push(item, next.asDest());
        }

        pub fn finish(self: *Self, dest: anytype) void {
            var next = streams.initInstance(First.Output, &self.rest, dest);
            var head = streams.initInstance(In, &self.first, next.asDest());
            head.finish();
            next.finish();
        }
    };
}
