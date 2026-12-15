//! Optional declarations on zrx's own types. A user's declaration with the
//! same name stays opaque unless it carries our private record type.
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
