const std = @import("std");
const z = @import("../../root.zig");

pub const Stage = struct {
    program: usize,
    node: ?usize = null,
    path: []const u8,
    name: []const u8,
    // The next sibling, skipping this operator's sub-pipes.
    end: usize = 0,
    next: ?usize = null,
    input: type = void,
    output: type = void,
    state_bytes: usize = 0,
    storage_bytes: usize = 0,
    boundary: bool = false,
    workers: ?usize = null,
    queue: ?struct {
        capacity: usize,
        storage: enum { inline_buffer, caller_owned },
        slot_bytes: usize,
        inline_bytes: usize,
    } = null,

    fn specialize(s: *Stage, Op: type, S: type, In: type) void {
        s.input = In;
        s.output = S.Output;
        s.state_bytes = @sizeOf(S);
        s.storage_bytes = if (@hasDecl(S, "Storage")) @sizeOf(S.Storage) else 0;
        s.boundary = @hasDecl(S, "zrx_boundary");
        const facts = z.meta.facts(Op);
        if (@hasField(@TypeOf(facts), "concurrent")) s.workers = facts.concurrent.workers;
        if (@hasField(@TypeOf(facts), "queue")) {
            const q = facts.queue;
            s.queue = .{
                .capacity = q.capacity,
                .storage = q.storage,
                .slot_bytes = @sizeOf(In),
                .inline_bytes = if (q.storage == .inline_buffer) @sizeOf(In) * q.capacity else 0,
            };
        }
    }
};

const Graph = z.meta.Graph;
const Program = struct { graph: Graph, chain_bytes: usize };

pub const Layout = struct {
    stages: []const Stage = &.{},
    programs: []const Program = &.{},

    /// All matching declarations in this build, in traversal order.
    pub fn indices(comptime self: Layout, comptime name: []const u8) []const usize {
        @setEvalBranchQuota(z.di.quota);
        comptime var hits: []const usize = &.{};
        inline for (self.stages, 0..) |s, i| {
            if (comptime std.mem.eql(u8, s.name, name)) hits = hits ++ .{i};
        }
        if (hits.len == 0) @compileError("perf: no stage named '" ++ name ++ "'; check the operator name");
        return hits;
    }

    pub fn index(comptime self: Layout, comptime name: []const u8) usize {
        const hits = comptime self.indices(name);
        if (hits.len != 1) @compileError("perf: several stages named '" ++ name ++ "'; use indices to iterate matching stages");
        return hits[0];
    }

    pub fn stage(comptime self: Layout, comptime name: []const u8) Stage {
        return self.stages[self.index(name)];
    }

    pub fn write(comptime self: Layout, writer: *std.Io.Writer) !void {
        @setEvalBranchQuota(z.di.quota);
        try writer.writeAll("{\"version\":1,\"kind\":\"layout\",\"programs\":[");
        inline for (self.programs, 0..) |p, i| {
            if (i != 0) try writer.writeByte(',');
            try writer.print("{{\"chain_bytes\":{d},\"nodes\":[", .{p.chain_bytes});
            inline for (p.graph.nodes, 0..) |n, j| {
                if (j != 0) try writer.writeByte(',');
                try std.json.Stringify.value(.{ .name = n.name, .kind = @tagName(n.kind), .parents = n.parents, .index = n.index }, .{}, writer);
            }
            try writer.writeAll("]}");
        }
        try writer.writeAll("],\"stages\":[");
        inline for (self.stages, 0..) |s, i| {
            if (i != 0) try writer.writeByte(',');
            try std.json.Stringify.value(.{
                .program = s.program,
                .node = s.node,
                .path = s.path,
                .name = s.name,
                .input = @as([]const u8, @typeName(s.input)),
                .input_bytes = @sizeOf(s.input),
                .output = if (s.output == z.End) null else @as(?[]const u8, @typeName(s.output)),
                .output_bytes = if (s.output == z.End) null else @as(?usize, @sizeOf(s.output)),
                .state_bytes = s.state_bytes,
                .storage_bytes = s.storage_bytes,
                .boundary = s.boundary,
                .workers = s.workers,
                .queue = s.queue,
            }, .{}, writer);
        }
        try writer.writeAll("]}\n");
    }
};

pub fn Children(Op: type) type {
    const facts = z.meta.facts(Op);
    if (!@hasField(@TypeOf(facts), "subpipes")) return @Tuple(&.{});
    const Parts = @TypeOf(facts.subpipes.get(@as(Op, undefined)));
    if (!z.di.isTuple(Parts)) @compileError("perf: subpipes.get must return a tuple of constructed pipes");
    for (z.di.types(Parts)) |P| if (!z.operator.isPipe(P)) @compileError("perf: subpipes.get must return a tuple of constructed pipes");
    return Parts;
}

pub fn describe(App: type, chains: ?[]const type) Layout {
    @setEvalBranchQuota(z.di.quota);
    var result: Layout = .{};
    visit(&result, App, chains);
    return result;
}

fn visit(l: *Layout, App: type, chains: ?[]const type) void {
    if (@typeInfo(App) != .@"struct" or !@hasDecl(App, "zrx_program")) @compileError("perf.Report: use a zrx program or a system of zrx programs");
    if (@hasField(App, "programs")) {
        if (App != @TypeOf(z.system(@as(@FieldType(App, "programs"), undefined)))) @compileError("perf.Report: use a zrx program or a system of zrx programs");
        for (z.di.types(@FieldType(App, "programs"))) |M| visit(l, M, chains);
        return;
    }
    const graph = z.inspect(@as(App, undefined));
    const program = l.programs.len;
    const Chain: ?type = if (chains) |types| types[program] else null;
    l.programs = l.programs ++ .{Program{ .graph = graph, .chain_bytes = if (Chain) |C| @sizeOf(C) else 0 }};
    const first = l.stages.len;
    walk(l, @FieldType(App, "pipe"), Chain, std.fmt.comptimePrint("{d}", .{program}));
    // External composites may expose children without exposing graph paths.
    // Leave node references absent rather than guessing an association.
    var count: usize = 0;
    for (graph.nodes) |n| if (n.kind == .operator) {
        count += 1;
    };
    if (count != l.stages.len - first) return;
    var rows = l.stages[first..][0..count].*;
    var at: usize = 0;
    for (graph.nodes, 0..) |n, i| {
        if (n.kind != .operator) continue;
        if (!std.mem.eql(u8, n.name, rows[at].name)) unreachable;
        rows[at].node = i;
        at += 1;
    }
    l.stages = l.stages[0..first] ++ rows;
}

fn walk(l: *Layout, Pipe: type, Chain: ?type, prefix: []const u8) void {
    var In = if (Chain) |C| C.Input else void;
    const ops = z.di.types(@FieldType(Pipe, "ops"));
    for (ops, 0..) |Op, i| {
        const path = std.fmt.comptimePrint("{s}/{d}", .{ prefix, i });
        var row: Stage = .{ .name = Op.zrx_operator, .program = l.programs.len - 1, .path = path };
        const parts = z.di.types(Children(Op));
        var nested: []const type = &.{};
        if (Chain) |C| {
            const S = C.StageTypes[i];
            row.specialize(Op, S, In);
            In = S.Output;
            const facts = z.meta.facts(S);
            if (@hasField(@TypeOf(facts), "chains")) nested = facts.chains;
            if (nested.len != parts.len) @compileError("perf: publish one specialized chain per sub-pipe in stage metadata");
        }
        const id = l.stages.len;
        l.stages = l.stages ++ .{row};
        for (parts, 0..) |P, j| walk(l, P, if (Chain != null) nested[j] else null, std.fmt.comptimePrint("{s}/{d}", .{ path, j }));
        row.end = l.stages.len;
        if (i + 1 < ops.len) row.next = row.end;
        l.stages = l.stages[0..id] ++ .{row} ++ l.stages[id + 1 ..];
    }
}
