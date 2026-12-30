//! An operator is a declaration. Its input determines the entire live chain.
const di = @import("di.zig");
const streams = @import("stream.zig");
const End = streams.End;

pub fn Runnable(comptime declaration: anytype) type {
    const S = if (@TypeOf(declaration) == Op) declaration.of(declaration.input orelse void) else declaration;
    return streams.Runnable(S);
}

/// The declaration tree and its metadata stay at compile time.
pub const Op = struct {
    input: ?type = null,
    specialize: fn (type) type,
    children: []const Op = &.{},
    declaration: type = struct {
        pub const zrx_meta = .{};
    },

    /// A known entry type lets a manual driver skip an explicit .of(T).
    fn Inferred(comptime op: Op) type {
        return op.of(op.input orelse @compileError("unknown input. Call .of(T) or put this operator after a source"));
    }

    pub fn init(comptime op: Op, deps: anytype, dest: anytype) op.Inferred().Live(@TypeOf(dest)) {
        return op.Inferred().init(deps, dest);
    }

    pub fn run(comptime op: Op, deps: anytype) void {
        return Runnable(op).runOne(deps, {});
    }

    pub fn runOne(comptime op: Op, deps: anytype, value: anytype) void {
        const In = op.input orelse @TypeOf(value);
        return op.of(In).runOne(deps, value);
    }

    /// Specialization is a query. It neither mutates the declaration nor binds DI.
    pub fn of(comptime op: Op, In: type) type {
        @setEvalBranchQuota(di.quota);
        const S = op.Checked(In);
        return struct {
            pub const operator = op;
            pub const zrx_meta = op.declaration.zrx_meta;
            pub const Input = S.Input;
            pub const Output = S.Output;
            pub const Live = S.Live;
            pub const init = S.init;

            pub fn runOne(deps: anytype, value: Input) void {
                return streams.pushAndFinish(@This(), deps, value);
            }

            pub fn run(deps: anytype) void {
                return Runnable(@This()).runOne(deps, {});
            }
        };
    }

    fn Checked(comptime op: Op, In: type) type {
        if (op.input) |T| if (T != In)
            @compileError("expected input " ++ @typeName(T) ++ ", received " ++ @typeName(In) ++ ". Supply the declared input or adapt it first");
        const S = op.specialize(In);
        if (S.Input != In)
            @compileError("of requested " ++ @typeName(In) ++ " but push declares " ++ @typeName(S.Input) ++ ". Use the declared input or adapt it first");
        return S;
    }

    /// Attach compile-time facts to this occurrence, including a whole pipe.
    pub fn withMeta(comptime op: Op, comptime data: anytype) Op {
        var tagged = op;
        tagged.declaration = struct {
            pub const zrx_meta = data;
        };
        return tagged;
    }

    pub fn spec(comptime make: anytype, comptime params: anytype) Op {
        return .{ .specialize = struct {
            fn Build(Input: type) type {
                return streams.stream(@call(.auto, make, .{Input} ++ params));
            }
        }.Build };
    }
};

fn asOp(comptime child: anytype) Op {
    if (@TypeOf(child) == Op) return child;
    if (@TypeOf(child) == type) {
        if (@typeInfo(child) != .@"struct" or !@hasDecl(child, "Input") or !@hasDecl(child, "Output") or !@hasDecl(child, "Live"))
            @compileError("pipe expects a stream, operator or tuple of operators");
        return .{ .input = child.Input, .declaration = child, .specialize = struct {
            fn Fixed(_: type) type {
                return child;
            }
        }.Fixed };
    }
    if (@typeInfo(@TypeOf(child)) != .@"struct" or !@typeInfo(@TypeOf(child)).@"struct".is_tuple)
        @compileError("pipe expects a stream, operator or tuple of operators");
    return pipe(child);
}

/// Normalize nested tuples and retain the declaration tree for metadata.
pub fn pipe(comptime ops: anytype) Op {
    @setEvalBranchQuota(di.quota);
    if (ops.len == 0) @compileError("pipe needs at least one operator");
    var children: [ops.len]Op = undefined;
    for (ops, 0..) |op, i| children[i] = asOp(op);
    const list = children;
    var result = list[0];
    for (list[1..]) |op| result = then(result, op);
    return .{ .input = list[0].input, .specialize = result.specialize, .children = &list };
}

fn then(comptime first: Op, comptime second: Op) Op {
    return .{ .specialize = struct {
        fn Build(In: type) type {
            const A = first.Checked(In);
            if (A.Output == End) @compileError("pipe ends at its sink. Move the next operator before the sink");
            const B = second.Checked(A.Output);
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
    }.Build };
}
