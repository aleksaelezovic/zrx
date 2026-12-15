//! Optional declarations on zrx's own types. A user's declaration with the
//! same name stays opaque unless it carries our private record type.
const di = @import("../di.zig");

fn Record(Owner: type, T: type) type {
    return struct {
        const owner = Owner;
        value: T,
    };
}

pub fn declare(Owner: type, comptime value: anytype) Record(Owner, @TypeOf(value)) {
    return .{ .value = value };
}

fn has(T: type) bool {
    if (!@hasDecl(T, "zrx_inspection")) return false;
    const R = @TypeOf(T.zrx_inspection);
    return @typeInfo(R) == .@"struct" and @hasField(R, "value") and R == Record(T, @FieldType(R, "value"));
}

pub fn get(T: type) if (has(T)) @FieldType(@TypeOf(T.zrx_inspection), "value") else @TypeOf(.{}) {
    return if (comptime has(T)) T.zrx_inspection.value else .{};
}

const unchanged = .{ .emission = .unchanged };
pub fn forwarding(Owner: type) @TypeOf(declare(Owner, unchanged)) {
    return declare(Owner, unchanged);
}

// A compile-time annotation in a map can supply its ordinary handler only
// when the enclosing program also gets the corresponding validation pass.
pub fn annotation(comptime h: anytype) ?type {
    if (@TypeOf(h) != type or @typeInfo(h) != .@"struct") return null;
    const data = get(h);
    return if (@hasField(@TypeOf(data), "validator")) data.validator else null;
}

pub fn lowered(comptime h: anytype) if (annotation(h) != null) type else @TypeOf(h) {
    return if (comptime annotation(h) != null) get(h).lowered else h;
}

// Discover claims through the same ordered children as layout. Public
// metadata on an arbitrary operator cannot opt it into trusted traversal.
pub fn validator(Op: type) ?type {
    const data = get(Op);
    if (@hasField(@TypeOf(data), "validator")) return data.validator;
    if (!@hasField(@TypeOf(data), "stage")) return null;
    if (!@hasField(@TypeOf(data), "paths"))
        @compileError("inspection: register paths before planning a sub-pipe");
    return validators(@TypeOf(Op.zrx_meta.zrx.subpipes.get(@as(Op, undefined))));
}

pub fn validators(Ops: type) ?type {
    @setEvalBranchQuota(di.quota);
    var found: ?type = null;
    for (di.types(Ops)) |Op| {
        if (validator(Op)) |V| {
            if (found != null and found != V) @compileError("inspection: conflicting program validators");
            found = V;
        }
    }
    return found;
}

// A direct Stage call from an opaque operator has no matching graph path.
pub fn Standalone(Op: type) type {
    return struct {
        pub fn Stage(comptime Env: type, comptime In: type) type {
            @setEvalBranchQuota(di.quota);
            if (validator(Op) != null)
                @compileError("proof: hidden claims cannot be verified, move assert or fits into the declared program pipe");
            return stage(Op, Env, In);
        }
    };
}

/// Internal entry for declared operators and their registered children.
pub fn stage(Op: type, Env: type, In: type) type {
    const data = get(Op);
    return if (@hasField(@TypeOf(data), "stage")) data.stage(Env, In) else Op.Stage(Env, In);
}
