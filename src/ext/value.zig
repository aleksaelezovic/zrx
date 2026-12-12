//! Private rules shared by extensions that read or retain an item.
const di = @import("../di.zig");

/// A byte array has a fixed length. A slice borrows its bytes. A holder
/// may store them inline, so its view lasts only as long as the holder.
pub const Bytes = enum { array, slice, holder };

pub fn bytes(comptime T: type) ?Bytes {
    switch (@typeInfo(T)) {
        .array => |a| if (a.child == u8) return .array,
        .pointer => |p| {
            if (p.attrs.@"volatile" or p.attrs.@"allowzero") return null;
            if (p.size == .slice and p.child == u8) return .slice;
            if (p.size == .one and @typeInfo(p.child) == .array and @typeInfo(p.child).array.child == u8) return .slice;
        },
        .@"struct" => {
            if (!@hasDecl(T, "text")) return null;
            const method = switch (@typeInfo(@TypeOf(T.text))) {
                .@"fn" => |f| f,
                else => return null,
            };
            if (!method.is_generic and method.param_types.len == 1 and
                method.param_types[0] == *const T and method.return_type == []const u8) return .holder;
        },
        else => {},
    }
    return null;
}

/// Only the bytes extension accepts an array by value.
pub fn isText(comptime T: type) bool {
    return switch (bytes(T) orelse return false) {
        .slice, .holder => true,
        .array => false,
    };
}

/// Take the address of the original item. A copy here would leave a
/// dangling view of an array or an inline field.
pub inline fn view(item: anytype) []const u8 {
    return switch (comptime bytes(@TypeOf(item.*)).?) {
        .array => item,
        .slice => item.*,
        .holder => item.text(),
    };
}

pub const Place = struct { Type: type, path: []const u8 };

/// Keep the first field path for callers that diagnose a borrow.
pub fn pointerIn(comptime T: type) ?Place {
    @setEvalBranchQuota(di.quota);
    return firstPointer(.{ .Type = T, .path = "" });
}

fn firstPointer(comptime here: Place) ?Place {
    if (@typeInfo(here.Type) == .pointer) return here;
    for (parts(here.Type, here.path)) |part| {
        if (firstPointer(part)) |found| return found;
    }
    return null;
}

fn within(comptime path: []const u8, comptime name: []const u8) []const u8 {
    return if (path.len == 0) name else path ++ "." ++ name;
}

/// Enumerate every kind explicitly so a new container cannot hide a pointer.
pub fn parts(comptime T: type, comptime path: []const u8) []const Place {
    return switch (@typeInfo(T)) {
        inline .optional, .array, .vector => |info| &.{.{ .Type = info.child, .path = path }},
        .error_union => |fallible| &.{.{ .Type = fallible.payload, .path = path }},
        inline .@"struct", .@"union" => |fields| {
            var places: [fields.field_names.len]Place = undefined;
            for (fields.field_names, fields.field_types, &places) |name, Field, *place| {
                place.* = .{ .Type = Field, .path = within(path, name) };
            }
            const found = places;
            return &found;
        },
        // A pointer is not made of what it points to, and is found as itself.
        .pointer,
        .type,
        .void,
        .bool,
        .noreturn,
        .int,
        .float,
        .comptime_float,
        .comptime_int,
        .undefined,
        .null,
        .error_set,
        .@"enum",
        .@"fn",
        .@"opaque",
        .frame,
        .@"anyframe",
        .enum_literal,
        .spirv,
        => &.{},
    };
}
