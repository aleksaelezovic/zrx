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
        const is_stream = @TypeOf(op) == type and @typeInfo(op) == .@"struct" and @hasDecl(op, "of") and @hasDecl(op, "Input");
        const is_tuple = @typeInfo(@TypeOf(op)) == .@"struct" and @typeInfo(@TypeOf(op)).@"struct".is_tuple;

        comptime {
            if (!is_stream and !is_tuple)
                @compileError("pipe expects a stream, operator or tuple of operators");
        }

        child.* = if (is_stream) op else sequence(op);
    }
    const list = children;
    return SequenceDeclaration(list[0].Input, &list, .{});
}

fn SequenceDeclaration(comptime known: ?type, comptime list: []const type, comptime metadata: anytype) type {
    const S = streams.genericStream(known, Sequence, .{list});

    return struct {
        pub const children = list;
        pub const meta = metadata;
        pub const Input = S.Input;
        pub const Output = S.Output;

        pub fn of(In: type) type {
            comptime {
                if (known != null and known.? != In)
                    @compileError("expected input " ++ @typeName(known.?) ++ ", received " ++ @typeName(In) ++ ". Supply the declared input or adapt it first");
            }

            return if (known == null) SequenceDeclaration(In, list, metadata) else @This();
        }

        pub fn withMeta(comptime data: anytype) type {
            return SequenceDeclaration(known, list, data);
        }

        pub const init = S.init;
        pub const run = streams.Driver(@This()).run;
        pub const runOne = streams.Driver(@This()).runOne;
    };
}

// Resolve the first stage before its suffix. The last stage is already
// a complete implementation of init, push and finish for a one-item list.
fn Sequence(In: type, comptime ops: []const type) type {
    const First = ops[0].of(In);
    if (ops.len == 1) return First;

    comptime {
        if (First.Output == streams.End)
            @compileError("pipe ends at its sink. Move the next operator before the sink");
    }

    // Only open a nested prefix. A whole pipe can stay intact at the end.
    if (@hasDecl(First, "children"))
        return Sequence(In, First.children ++ ops[1..]);

    const Rest = Sequence(First.Output, ops[1..]);
    return struct {
        pub const Input = In;
        pub const Output = Rest.Output;

        pub fn init(deps: anytype, dest: anytype) Joined(In, @TypeOf(First.init(deps, Rest.init(deps, dest)))) {
            return .{ .first = First.init(deps, Rest.init(deps, dest)) };
        }
    };
}

fn Joined(In: type, First: type) type {
    return struct {
        first: First,

        pub fn push(self: *@This(), item: In) streams.Flow {
            return self.first.push(item);
        }

        pub fn finish(self: *@This()) void {
            self.first.finish();
            self.first.dest.finish();
        }
    };
}
