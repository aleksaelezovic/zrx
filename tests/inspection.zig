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

test "an analyzer counts incoming paths before bindings or stage specialization" {
    const Unbound = struct {
        pub const name = "custom";
        pub const zrx_operator = {};
        pub const zrx_inspection = 42;
        pub fn Out(_: type, _: type) type {
            @compileError("inspect called Out");
        }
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
