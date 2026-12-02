const std = @import("std");
const inspection = @import("../inspection.zig");
const metadata = @import("../inspection/metadata.zig");
const math = @import("math.zig");

fn labelText(w: *std.Io.Writer, bytes: []const u8) !void {
    for (bytes) |c| switch (c) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '"' => try w.writeAll("&quot;"),
        // Graphviz expands escapes such as \N even inside an HTML label.
        '\\' => try w.writeAll("\\\\"),
        else => try w.writeByte(c),
    };
}

/// Render a graph from zrx.inspect as Graphviz DOT.
pub fn write(comptime g: inspection.Graph, w: *std.Io.Writer) !void {
    try w.writeAll("digraph pipeline {\n graph [rankdir=TB, bgcolor=\"white\"]; node [shape=box, style=rounded, fontname=\"Helvetica\"];\n");
    inline for (g.nodes, 0..) |n, id| {
        try w.print(" n{d} [label=<{d}  ", .{ id, id });
        const bold = switch (n.kind) {
            .operator, .case, .otherwise, .join => true,
            else => false,
        };
        if (bold) try w.writeAll("<B>");
        try labelText(w, n.name);
        if (n.index != null and n.kind != .otherwise) try w.print(" {d}", .{n.index.?});
        if (bold) try w.writeAll("</B>");
        if (comptime isBoundary(n)) try w.writeAll("  |  task boundary");
        if (comptime detail(n)) |text| {
            try w.writeAll("<BR/>");
            try labelText(w, text);
        }
        try w.writeAll(">];\n");
        inline for (n.parents) |p| try w.print(" n{d} -> n{d};\n", .{ p, id });
    }
    try w.writeAll("}\n");
}

fn isBoundary(node: inspection.Node) bool {
    return node.kind == .operator and @hasField(@TypeOf(metadata.get(node.declaration.?)), "boundary");
}

fn detail(node: inspection.Node) ?[]const u8 {
    const item: Expr = .{ .text = "item", .root = true };
    if (node.kind == .case) return describe(node.declaration.?.predicate, item).text;
    if (node.kind != .operator) return null;
    const data = metadata.get(node.declaration.?);
    if (@hasField(@TypeOf(data), "format")) return std.fmt.comptimePrint("\"{f}\"", .{std.zig.fmtString(data.format)});
    if (@hasField(@TypeOf(data), "handler")) return describe(data.handler, item).text;
    return null;
}

const Expr = struct {
    text: []const u8,
    compound: bool = false,
    root: bool = false,

    fn operand(e: Expr) []const u8 {
        return if (e.compound) "(" ++ e.text ++ ")" else e.text;
    }
};

fn describe(comptime h: anytype, in: Expr) Expr {
    if (@TypeOf(h) != type) {
        const name = "custom function";
        return .{ .text = if (in.root) name else name ++ "(" ++ in.text ++ ")" };
    }
    const data = metadata.get(h);
    if (@hasField(@TypeOf(data), "steps")) {
        var e = in;
        for (data.steps) |step| e = describe(step, e);
        return e;
    }
    if (@hasField(@TypeOf(data), "field")) {
        return .{ .text = (if (in.root) "" else in.operand() ++ ".") ++ @tagName(data.field) };
    }
    if (@hasField(@TypeOf(data), "comparison")) {
        const op = switch (data.comparison) {
            .eq => " == ",
            .neq => " != ",
            .gte => " >= ",
            .gt => " > ",
            .lte => " <= ",
            .lt => " < ",
        };
        return .{ .text = in.operand() ++ op ++ literal(data.operand), .compound = true };
    }
    if (h == math.neg) return .{ .text = "-" ++ in.operand(), .compound = true };
    if (!@hasDecl(h, "zrx_math")) return .{ .text = "handler(" ++ in.text ++ ")" };
    const info = h.zrx_math;
    const T = @TypeOf(info);
    if (@typeInfo(T) != .@"struct" or !@hasField(T, "mark") or @TypeOf(info.mark) != @TypeOf(math.sum.zrx_math.mark))
        return .{ .text = "handler(" ++ in.text ++ ")" };
    if (@hasField(T, "arithmetic")) {
        const a = info.arithmetic;
        const rhs = literal(a.operand);
        if (a.checked or a.op == .div or a.op == .mod) {
            const prefix = if (a.checked) "checked." else "";
            return .{ .text = prefix ++ @tagName(a.op) ++ "(" ++ in.text ++ ", " ++ rhs ++ ")" };
        }
        const op = switch (a.op) {
            .add => " + ",
            .sub => " - ",
            .mul => " * ",
            else => unreachable,
        };
        return .{ .text = in.operand() ++ op ++ rhs, .compound = true };
    }
    return .{ .text = info.reduction };
}

fn literal(comptime v: anytype) []const u8 {
    return switch (@typeInfo(@TypeOf(v))) {
        .int, .comptime_int, .float, .comptime_float => std.fmt.comptimePrint("{d}", .{v}),
        .bool => if (v) "true" else "false",
        .enum_literal => "." ++ @tagName(v),
        .@"enum" => if (std.enums.tagName(@TypeOf(v), v)) |tag| "." ++ tag else std.fmt.comptimePrint("{d}", .{@backingInt(v)}),
        .null => "null",
        else => "<operand>",
    };
}
