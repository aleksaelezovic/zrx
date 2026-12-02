//! Declared item flow, in predecessor order. Only the program type is read.
const di = @import("di.zig");
const metadata = @import("inspection/metadata.zig");

pub const Node = struct {
    kind: enum { source, operator, arm, case, otherwise, path, handled_error, join },
    name: []const u8,
    /// The associated declaration, when present. For handled_error this is the error-set type.
    declaration: ?type = null,
    /// Zero-based position of an arm in a branch or a case in a route.
    index: ?usize = null,
    parents: []const usize = &.{},
};

pub const Graph = struct { nodes: []const Node };

pub inline fn inspect(program: anytype) Graph {
    return comptime build(@TypeOf(program));
}

fn build(P: type) Graph {
    @setEvalBranchQuota(di.quota);
    if (!@import("program.zig").isProgram(P) or !@hasField(P, "source") or !@hasField(P, "pipe"))
        @compileError("inspect expects one program made by zrx.program");
    var count: Builder = .{};
    count.walk(P);
    var nodes: [count.len]Node = undefined;
    var fill: Builder = .{ .storage = &nodes };
    fill.walk(P);
    const owned = nodes;
    return .{ .nodes = &owned };
}

const Builder = struct {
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
        return g.add(.{ .kind = .source, .name = @typeName(S), .declaration = S });
    }

    pub fn pipe(g: *Builder, P: type, start: usize, continues: bool) usize {
        const ops = di.types(@FieldType(P, "ops"));
        var tail = start;
        for (ops, 0..) |Op, i| {
            tail = g.add(.{ .kind = .operator, .name = Op.name, .declaration = Op, .parents = &.{tail} });
            const data = metadata.get(Op);
            if (@hasField(@TypeOf(data), "paths")) tail = data.paths(g, tail, i + 1 < ops.len or continues);
        }
        return tail;
    }
};
