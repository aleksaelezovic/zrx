//! Read public facts from a declaration's zrx_meta.zrx namespace.
pub const Graph = @import("inspection.zig").Graph;
/// The chain types used by run, specialized with the supplied binding types.
pub const specialize = @import("program.zig").specialize;

fn Facts(Decl: type) type {
    if (@typeInfo(Decl) != .@"struct" or !@hasDecl(Decl, "zrx_meta")) return @TypeOf(.{});
    const T = @TypeOf(Decl.zrx_meta);
    return if (@hasField(T, "zrx")) @FieldType(T, "zrx") else @TypeOf(.{});
}

/// The zrx namespace, or an empty record when the declaration has none.
pub fn facts(Decl: type) Facts(Decl) {
    return if (Facts(Decl) == @TypeOf(.{})) .{} else Decl.zrx_meta.zrx;
}

fn Handler(Op: type) type {
    const T = Facts(Op);
    return if (@hasField(T, "handler")) @FieldType(T, "handler") else void;
}

/// The function or composite handler published by an operator, if present.
pub fn handler(Op: type) ?Handler(Op) {
    return if (Handler(Op) == void) null else facts(Op).handler;
}

/// What every emission represents, including emissions from finish.
/// This says nothing about order, count, side effects or completion.
pub const Emission = enum {
    unknown,
    unchanged,
    filtered,
    mapped,
    grouped,
    elements,
    terminal,
    // These operators delegate emission to graph paths.
    dispatch,
    nested,
};

/// Only records belonging to the declaring operator can establish a rule.
pub fn emission(Op: type) Emission {
    const data = @import("inspection/metadata.zig").get(Op);
    return if (@hasField(@TypeOf(data), "emission")) data.emission else .unknown;
}
