//! Item flow in predecessor order. Public inspect reads declarations only.
const di = @import("di.zig");
const program = @import("program.zig");
const metadata = @import("inspection/metadata.zig");

pub const Node = struct {
    kind: enum { source, operator, arm, case, otherwise, path, handled_error, join },
    name: []const u8,
    /// Relationship to the input, including values sent at finish.
    emission: @import("meta.zig").Emission = .unknown,
    /// A source output type, when known before specialization.
    item: ?type = null,
    /// Present only when matching this declaration to a specialized pipe.
    input: ?type = null,
    /// The associated declaration, when present. For handled_error this is the error-set type.
    declaration: ?type = null,
    /// Zero-based position of an arm in a branch or a case in a route.
    index: ?usize = null,
    parents: []const usize = &.{},
};

pub const Graph = struct { nodes: []const Node };

pub inline fn inspect(app: anytype) Graph {
    return comptime build(@TypeOf(app), null);
}

pub fn build(P: type, Chain: ?type) Graph {
    @setEvalBranchQuota(di.quota);
    if (!program.isOwn(P) or !@hasField(P, "pipe"))
        @compileError("inspect expects one program made by zrx.program");
    var count: Builder = .{};
    count.walk(P);
    var nodes: [count.len]Node = undefined;
    var fill: Builder = .{ .storage = &nodes, .plans = if (Chain) |C| &.{C} else null };
    fill.walk(P);
    const owned = nodes;
    return .{ .nodes = &owned };
}

const Builder = struct {
    plans: ?[]const type = null,
    storage: ?[]Node = null,
    len: usize = 0,

    fn walk(g: *Builder, P: type) void {
        const start = g.source(@FieldType(P, "source"));
        _ = g.pipe(@FieldType(P, "pipe"), start, false);
    }

    pub fn add(g: *Builder, node: Node) usize {
        const id = g.len;
        g.len += 1;
        if (g.storage) |slots| {
            const parents = node.parents[0..node.parents.len].*;
            slots[id] = node;
            slots[id].parents = &parents;
        }
        return id;
    }

    pub fn source(g: *Builder, S: type) usize {
        const data = metadata.get(S);
        if (@hasField(@TypeOf(data), "sources")) return data.sources(g);
        return g.add(.{ .kind = .source, .name = @typeName(S), .declaration = S, .item = if (@hasDecl(S, "Item")) S.Item else null });
    }

    pub fn pipe(g: *Builder, P: type, start: usize, continues: bool) usize {
        const ops = di.types(@FieldType(P, "ops"));
        const Chain: ?type = if (g.plans) |pending| blk: {
            if (pending.len == 0 or pending[0].PipeType != P)
                @compileError("inspection: declared path differs from the planned sub-pipe");
            g.plans = pending[1..];
            break :blk pending[0];
        } else null;
        var tail = start;
        for (ops, 0..) |Op, i| {
            const In = if (Chain) |C| (if (i == 0) C.Input else C.StageTypes[i - 1].Output) else null;
            tail = g.add(.{ .kind = .operator, .input = In, .name = Op.zrx_operator, .emission = @import("meta.zig").emission(Op), .declaration = Op, .parents = &.{tail} });
            const data = metadata.get(Op);
            if (@hasField(@TypeOf(data), "paths")) {
                const rest = g.plans;
                if (Chain) |C| g.plans = @import("meta.zig").facts(C.StageTypes[i]).chains;
                tail = data.paths(g, tail, i + 1 < ops.len or continues);
                if (g.plans) |pending| if (pending.len != 0)
                    @compileError("inspection: missing declared sub-pipe path");
                g.plans = rest;
            }
        }
        return tail;
    }
};
