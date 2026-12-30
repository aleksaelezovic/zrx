//! A pipe keeps its declared children for inspection. Once the first input
//! is known, every downstream stage can be specialized in sequence.
const di = @import("di.zig");
const streams = @import("stream.zig");

pub fn pipe(comptime ops: anytype) type {
    @setEvalBranchQuota(di.quota);

    comptime {
        if (ops.len == 0)
            @compileError("pipe needs at least one operator");
    }

    var children: [ops.len]type = undefined;
    for (ops, &children) |op, *child| {
        const is_stream = @TypeOf(op) == type and @typeInfo(op) == .@"struct" and @hasDecl(op, "of") and @hasDecl(op, "Input");
        const is_tuple = @typeInfo(@TypeOf(op)) == .@"struct" and @typeInfo(@TypeOf(op)).@"struct".is_tuple;

        comptime {
            if (!is_stream and !is_tuple)
                @compileError("pipe expects a stream, operator or tuple of operators");
        }

        child.* = if (is_stream) op else pipe(op);
    }
    const list = children;
    return streams.Pending(list[0].Input, Pipe, .{&list}, &list, null);
}

fn Pipe(In: type, comptime children: []const type) type {
    var Chain = children[0].of(In);
    for (children[1..]) |Next| {
        comptime {
            if (Chain.Output == streams.End)
                @compileError("pipe ends at its sink. Move the next operator before the sink");
        }

        Chain = Pair(Chain, Next.of(Chain.Output));
    }
    return streams.Concrete(Chain, children, .{});
}

fn Pair(A: type, B: type) type {
    return struct {
        pub const Input = A.Input;
        pub const Output = B.Output;

        pub fn Live(D: type) type {
            return A.Live(B.Live(D));
        }

        pub fn init(deps: anytype, dest: anytype) Live(@TypeOf(dest)) {
            return A.init(deps, B.init(deps, dest));
        }
    };
}
