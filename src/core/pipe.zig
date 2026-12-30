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
        pub const Input = In;
        pub const Output = Rest.Output;
        first: di.Fresh(First.Spec),
        rest: di.Fresh(Rest),

        pub fn push(self: *@This(), item: Input, dest: anytype) streams.Flow {
            var next = Next(@TypeOf(dest)){ .rest = &self.rest.value, .dest = dest };
            return self.first.value.push(item, next.receiver());
        }

        pub fn flush(self: *@This(), dest: anytype) void {
            if (@hasDecl(First.Spec, "flush")) {
                var next = Next(@TypeOf(dest)){ .rest = &self.rest.value, .dest = dest };
                self.first.value.flush(next.receiver());
            }
            if (@hasDecl(Rest, "flush")) self.rest.value.flush(dest);
        }

        // Borrow the rest of the sequence and the destination for one call.
        fn Next(D: type) type {
            return struct {
                rest: *Rest,
                dest: D,

                pub fn push(self: *@This(), item: First.Output) streams.Flow {
                    return self.rest.push(item, self.dest);
                }

                fn receiver(self: *@This()) streams.Receiver(First.Output, @This()) {
                    return @ptrCast(self);
                }
            };
        }
    };
}
