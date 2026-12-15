//! Bounded test sources. Both hand ordinary values to the same pipe.
const std = @import("std");
const sources = @import("sources.zig");

/// Emit every value once unless the consumer stops. No table of inputs.
pub fn every(comptime T: type) @TypeOf(sources.fromProducer(T, Enumerate(T).run)) {
    return sources.fromProducer(T, Enumerate(T).run);
}

fn Enumerate(T: type) type {
    const count = size(T);
    if (count == 0) @compileError("testing.every needs a nonempty domain");
    return struct {
        fn run(out: anytype) !void {
            for (0..count) |n| {
                if (try out.push(value(T, n)) == .done) return;
            }
        }
    };
}

/// One value per std.testing.fuzz invocation. Bind its Smith to run.
pub fn fuzz(comptime T: type) @TypeOf(sources.fromProducer(T, Generate(T).run)) {
    return sources.fromProducer(T, Generate(T).run);
}

fn Generate(T: type) type {
    return struct {
        fn run(smith: *std.testing.Smith, out: anytype) !void {
            _ = try out.push(smith.value(T));
        }
    };
}

fn unsupported(T: type) noreturn {
    @compileError("testing.every cannot enumerate " ++ @typeName(T) ++ ", use integers, bool, exhaustive enums, tagged unions, arrays or records");
}

fn bounded(n: comptime_int) usize {
    if (n > std.math.maxInt(usize))
        @compileError("testing.every domain exceeds usize, use a smaller type or testing.fuzz");
    return n;
}

fn size(T: type) usize {
    var count: comptime_int = 1;
    switch (@typeInfo(T)) {
        .void => {},
        .bool => return 2,
        .int => |i| return bounded(1 << i.bits),
        .@"enum" => |e| return if (e.mode == .exhaustive) e.field_names.len else unsupported(T),
        .@"union" => |u| {
            if (u.tag_type == null) unsupported(T);
            count = 0;
            for (u.field_types) |F| count += size(F);
        },
        .@"struct" => |s| {
            for (s.field_types, s.field_attrs) |F, attr| {
                if (attr.@"comptime") unsupported(T);
                count = bounded(count * @as(comptime_int, size(F)));
            }
        },
        .array => |arr| {
            if (arr.sentinel_ptr != null) unsupported(T);
            if (arr.len == 0) return 1;
            const radix: comptime_int = size(arr.child);
            if (radix == 1) return 1;
            if (radix == 0) return 0;
            for (0..arr.len) |_| count = bounded(count * radix);
        },
        else => unsupported(T),
    }
    return bounded(count);
}

// Decode a mixed-radix index, constructing only the current item.
fn value(comptime T: type, index: usize) T {
    var n = index;
    switch (@typeInfo(T)) {
        .void => return {},
        .bool => return n == 1,
        .int => return @intCast(@as(i128, n) + std.math.minInt(T)),
        .@"enum" => |e| {
            inline for (e.field_names, 0..) |name, i| if (i == n) return @field(T, name);
            unreachable;
        },
        .@"union" => |u| {
            inline for (u.field_names, u.field_types) |name, F| {
                const radix = comptime size(F);
                if (radix != 0 and n < radix) return @unionInit(T, name, value(F, n));
                n -= radix;
            }
            unreachable;
        },
        .@"struct" => |s| {
            var out: T = undefined;
            inline for (s.field_names, s.field_types) |name, F| {
                const radix = comptime size(F);
                @field(out, name) = value(F, n % radix);
                n /= radix;
            }
            return out;
        },
        .array => |arr| {
            var out: T = undefined;
            if (arr.len == 0) return out;
            const radix = comptime size(arr.child);
            for (&out) |*v| {
                v.* = value(arr.child, n % radix);
                n /= radix;
            }
            return out;
        },
        else => unreachable,
    }
}
