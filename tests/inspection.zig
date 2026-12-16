const std = @import("std");
const z = @import("zrx");

fn id(comptime graph: anytype, comptime name: []const u8, comptime occurrence: usize) usize {
    var seen: usize = 0;
    for (graph.nodes, 0..) |n, i| {
        if (!std.mem.eql(u8, n.name, name)) continue;
        if (seen == occurrence) return i;
        seen += 1;
    }
    @compileError("missing node " ++ name);
}

test "trusted item flow, public predicate and clamp descriptions" {
    const pred = z.all(.{ z.not(z.lt(10)), z.any(.{ z.eq(10), z.gt(10) }) });
    const data = z.meta.facts(pred);
    try std.testing.expect(data.junction == .all);
    try std.testing.expect(z.meta.facts(data.predicates[0]).junction == .not);
    try std.testing.expect(z.meta.facts(data.predicates[1]).junction == .any);
    const required = z.require(pred, error.Invalid);
    try std.testing.expect(z.meta.facts(required).predicate == pred);
    const clamp = z.ext.math.clamp(10, 20);
    try std.testing.expect(clamp.zrx_meta.math.clamp.lo == 10);
    const graph = z.inspect(z.program(z.fromValue(@as(u8, 11)), .{
        z.filter(pred), z.map(clamp), z.queue(2), z.batch(2), z.flatten(), z.drain(),
    }));
    const expected = [_]z.meta.Emission{ .filtered, .mapped, .unchanged, .grouped, .elements, .terminal };
    inline for (expected, 1..) |emission, i| {
        try std.testing.expect(graph.nodes[i].emission == emission);
        try std.testing.expect(z.meta.emission(graph.nodes[i].declaration.?) == emission);
    }
}

test "an analyzer counts incoming paths before bindings or stage specialization" {
    const Unbound = struct {
        pub const zrx_operator = "custom";
        pub const zrx_inspection = 42;
        pub fn Stage(_: type, _: type) type {
            @compileError("inspect called Stage");
        }
    };
    const app = z.program(z.fromValue(@as(u32, 5)), .{
        z.route(.{ z.when(z.ge(10), .{Unbound{}}), z.otherwise(.{z.take(2)}) }), z.queue(2), z.drain(),
    });
    const graph = z.inspect(app);
    const join = comptime id(graph, "rejoin", 0);
    try std.testing.expectEqual(.join, graph.nodes[join].kind);
    try std.testing.expectEqualSlices(usize, &.{ comptime id(graph, "custom", 0), comptime id(graph, "take", 0) }, graph.nodes[join].parents);
    try std.testing.expectEqualSlices(usize, &.{join}, graph.nodes[comptime id(graph, "queue", 0)].parents);
    inline for (graph.nodes, 0..) |n, i| for (n.parents) |parent| try std.testing.expect(parent < i);
}

test "copying inspection metadata cannot add paths to a custom operator" {
    const Custom = struct {
        pub const zrx_operator = "custom";
        pub const zrx_inspection = @TypeOf(z.concurrent(2, .{z.take(1)})).zrx_inspection;

        pub fn Stage(_: type, _: type) type {
            @compileError("inspect called Stage");
        }
    };
    const graph = z.inspect(z.program(z.range(u32, 0, 3), .{ Custom{}, z.drain() }));
    try std.testing.expectEqual(3, graph.nodes.len);
    try std.testing.expectEqualStrings("custom", graph.nodes[1].name);
}

test "terminal route arms and unmatched items have no common continuation" {
    const app = z.program(z.range(u32, 0, 3), .{z.route(.{z.when(z.ge(1), .{z.branch(.{ .{z.drain()}, .{z.drain()} })})})});
    const graph = z.inspect(app);
    inline for (graph.nodes) |n| try std.testing.expect(n.kind != .join);
    try std.testing.expectEqualSlices(usize, &.{comptime id(graph, "route", 0)}, graph.nodes[comptime id(graph, "no match: drop", 0)].parents);
    try std.testing.expectEqual(1, graph.nodes[comptime id(graph, "arm", 1)].index.?);
}

test "a merged source and a worker body appear once" {
    const source = z.merge(.{ z.range(u32, 0, 2), z.fromValue(@as(u32, 7)) });
    const app = z.program(source, .{ z.concurrent(3, .{z.take(1)}), z.drain() });
    const graph = z.inspect(app);
    try std.testing.expectEqualSlices(usize, &.{ 0, 1 }, graph.nodes[comptime id(graph, "merge", 0)].parents);
    try std.testing.expectEqualSlices(usize, &.{comptime id(graph, "worker", 0)}, graph.nodes[comptime id(graph, "take", 0)].parents);
}

test "using keeps the input while each creates a source and tags its output" {
    const app = z.program(z.fromValue(@as(u32, 2)), .{
        z.using(z.constant(.{}), .{z.take(1)}),
        z.each(z.fromValue, .{z.skip(0)}),
        z.drain(),
    });
    const graph = z.inspect(app);
    const names = .{ "using", "take", "each", "source per item", "skip", "tag with outer item", "drain" };
    try std.testing.expectEqual(names.len + 1, graph.nodes.len);
    inline for (names, 0..) |name, i| {
        try std.testing.expectEqualStrings(name, graph.nodes[i + 1].name);
        try std.testing.expectEqualSlices(usize, &.{i}, graph.nodes[i + 1].parents);
    }
}

test "a request gets its own nested pipe without a listener or an Io" {
    const http = z.ext.http;
    const app = z.program(http.connections(), .{http.serve(.{http.status(.ok)})});
    const graph = z.inspect(app);
    const requests = comptime id(graph, "requests per connection", 0);
    try std.testing.expectEqual(http.Request, graph.nodes[requests].declaration.?);
    try std.testing.expectEqualSlices(usize, &.{requests}, graph.nodes[comptime id(graph, "http.status", 0)].parents);
}

test "an attempt joins both paths while a recover ends its error path" {
    const app = z.program(z.fromValue(@as(u32, 2)), .{
        z.attempt(.{z.take(1)}, error{Invalid}, .{z.skip(0)}),
        z.recover(error{Disconnected}, .{z.drain()}),
        z.drain(),
    });
    const graph = z.inspect(app);
    const join = comptime id(graph, "rejoin", 0);
    try std.testing.expectEqualSlices(usize, &.{ comptime id(graph, "take", 0), comptime id(graph, "skip", 0) }, graph.nodes[join].parents);
    const errors = comptime blk: {
        var found: []const usize = &.{};
        for (graph.nodes, 0..) |node, index| {
            if (node.kind == .handled_error) found = found ++ .{index};
        }
        break :blk found;
    };
    try std.testing.expectEqual(2, errors.len);
    try std.testing.expectEqual(error{Invalid}, graph.nodes[errors[0]].declaration.?);
    const recovered = errors[1];
    try std.testing.expectEqual(error{Disconnected}, graph.nodes[recovered].declaration.?);
    try std.testing.expectEqualSlices(usize, &.{recovered}, graph.nodes[comptime id(graph, "drain", 0)].parents);
    try std.testing.expectEqualSlices(usize, &.{comptime id(graph, "recover", 0)}, graph.nodes[comptime id(graph, "drain", 1)].parents);
}

const math = z.ext.math;

const DeductFee = struct {
    pub const zrx_operator = "deductFee";
    pub const zrx_meta = .{
        .zrx = .{ .handler = math.sub(250) },
        .billing = .{ .unit = "cents" },
    };

    pub fn Stage(_: type, In: type) type {
        return struct {
            pub const Output = In;

            pub fn push(_: *@This(), item: In, down: anytype) !z.Flow {
                return down.push(zrx_meta.zrx.handler.call(.{}, .{item}));
            }
        };
    }
};

// Consumer code imports only the public zrx module.
fn report(comptime graph: anytype) []const u8 {
    var rows: []const u8 = "";
    for (graph.nodes) |node| {
        if (node.kind != .operator) continue;
        const h = z.meta.handler(node.declaration.?) orelse continue;
        const a = math.meta.arithmetic(h) orelse continue;
        rows = rows ++ std.fmt.comptimePrint("{s}: {t} {d}, checked={}\n", .{
            node.name, a.op, a.operand, a.checked,
        });
    }
    return rows;
}

fn identity(n: i32) i32 {
    return n;
}

fn record(out: *i32, n: i32) void {
    out.* = n;
}

test "one external inspector reads both operators and skips missing facts" {
    const p = z.program(z.fromValue(@as(i32, 1000)), .{
        z.map(math.sub(250)), DeductFee{}, z.map(identity), z.forEach(record),
    });
    const graph = z.inspect(p);
    try std.testing.expectEqualStrings("map: sub 250, checked=false\ndeductFee: sub 250, checked=false\n", comptime report(graph));
    var output: i32 = 0;
    p.run(.{&output});
    try std.testing.expectEqual(500, output);
}

test "math reader preserves the operand type and accepts external declarations" {
    const Example = struct {
        pub const zrx_meta = .{ .math = .{ .arithmetic = .{
            .op = .mul,
            .operand = @as(f32, 0.5),
            .checked = false,
        } } };
    };
    const fact = comptime math.meta.arithmetic(Example).?;
    try std.testing.expectEqual(math.meta.Arithmetic(f32), @TypeOf(fact));
    try std.testing.expectEqual(.mul, fact.op);
    try std.testing.expectEqual(@as(f32, 0.5), fact.operand);
}

test "the renderer uses graph structure and escapes format literals as label text" {
    const p = z.program(z.fromValue(@as(u32, 7)), .{
        z.route(.{z.when(z.lt(8), .{z.take(1)})}),
        z.print(*std.Io.Writer, "<&> {d}\n"),
    });
    const graph = z.inspect(p);
    var buffer: [2048]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try z.ext.graphviz.write(graph, &writer);
    for ([_][]const u8{ "item &lt; 8", "&quot;&lt;&amp;&gt; {d}\\\\n&quot;", "<B>rejoin</B>" }) |part|
        try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), part) != null);
}

test "the visualizer labels an external operator through its published handler" {
    const p = z.program(z.fromValue(@as(i32, 1000)), .{
        z.map(math.sub(250)), DeductFee{}, z.drain(),
    });
    var buf: [2048]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buf);
    const graph = z.inspect(p);
    try z.ext.graphviz.write(graph, &writer);
    for ([_][]const u8{ "<B>map</B><BR/>item - 250", "<B>deductFee</B><BR/>item - 250" }) |label|
        try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), label) != null);
}

test "stoppable preserves the inspected sources of a merge" {
    const ticks = z.ext.time.ticks(.fromSeconds(1));
    const merged = z.merge(.{ ticks, ticks });
    var source = z.stoppable(merged, std.testing.io);
    const graph = z.inspect(z.program(source.ref(), .{z.drain()}));
    try std.testing.expectEqualSlices(usize, &.{ 0, 1 }, graph.nodes[comptime id(graph, "merge", 0)].parents);
    try std.testing.expect(graph.nodes[0].declaration == @TypeOf(ticks));
}
