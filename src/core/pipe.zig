//! Sequential composition and tuple normalization.
const Pipe = @import("../core.zig").Pipe;

/// Each prefix is a push source for the next pipe. Only the last pipe sees
/// the outer destination, even when this whole pipe is used as a prefix.
pub fn pipe(comptime ops: anytype) Pipe {
    @setEvalBranchQuota(100_000);
    const children = comptime pipes(ops, .pipe);
    comptime var chain = children[0];
    inline for (children[1..]) |next| chain = connect(chain, next);
    chain.metadata = .{};
    return chain.withMetadata("name", "pipe");
}

fn connect(comptime first: Pipe, comptime next: Pipe) Pipe {
    const A = first.implementation;
    const B = next.implementation;
    const Pair = struct {
        pub const parallel = A.parallel or B.parallel;

        pub fn Output(In: type, Env: type) type {
            const T = A.Output(In, Env);
            if (T == void) {
                const name = first.metadata.get("name");
                const label: []const u8 = if (@typeInfo(@TypeOf(name)) == .pointer) name else "this pipe";
                @compileError("nothing can follow " ++ label ++ ": it is a sink");
            }
            return B.Output(T, Env);
        }

        pub fn run(env: anytype, up: anytype, out: anytype) !void {
            const Prefix = struct {
                pub const Item = A.Output(@TypeOf(up.*).Item, @TypeOf(env.*));
                source: @TypeOf(up),

                pub fn run(self: @This(), deps: anytype, down: anytype) !void {
                    return A.run(deps, self.source, down);
                }
            };
            return B.run(env, &Prefix{ .source = up }, out);
        }
    };
    // Keep the last operator's name for diagnostics while building the chain.
    return .{ .implementation = Pair, .metadata = next.metadata };
}

pub fn isTuple(T: type) bool {
    return @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple;
}

pub const Kind = enum { pipe, branch, route };

pub fn pipes(comptime ops: anytype, comptime kind: Kind) [ops.len]Pipe {
    if (!isTuple(@TypeOf(ops)) or ops.len == 0)
        @compileError(@tagName(kind) ++ " expects a tuple of at least one pipe, found " ++ @typeName(@TypeOf(ops)));
    var children: [ops.len]Pipe = undefined;
    for (ops, 0..) |op, i| {
        const is_case = @typeInfo(@TypeOf(op)) == .@"struct" and @hasField(@TypeOf(op), "predicate");
        if (kind == .route) {
            if (!is_case) @compileError("route expects cases: wrap each pipe in when(predicate, pipe) or otherwise(pipe)");
            if (@TypeOf(op.predicate) == @TypeOf(null) and i + 1 < ops.len)
                @compileError("otherwise takes every item, so no case after it is reached: put it last");
        } else if (is_case) @compileError("branch gives every path each item: use route for when and otherwise");
        children[i] = normalize(if (kind == .route) op.pipe else op);
    }
    return children;
}

pub fn normalize(comptime child: anytype) Pipe {
    if (@TypeOf(child) == Pipe) return child;
    if (isTuple(@TypeOf(child))) return pipe(child);
    @compileError("expected a pipe or a tuple of pipes, found " ++ @typeName(@TypeOf(child)));
}
