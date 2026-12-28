//! Flat views borrow groups of values owned by the caller or a provider.
const std = @import("std");
const assert = @import("assert.zig");
const types = @import("types.zig");

pub const Deps = Flat(@TypeOf(.{}));

fn Flat(Groups: type) type {
    return struct {
        const Self = @This();
        pub const empty: Self = .{ .groups = .{} };
        groups: Groups,

        pub fn extend(self: Self, local: anytype) Flat(@TypeOf(.{local} ++ self.groups)) {
            return .{ .groups = .{local} ++ self.groups };
        }

        pub fn get(self: Self, T: type) T {
            inline for (self.groups) |group| {
                const fields = @typeInfo(@TypeOf(group.*)).@"struct".field_types;
                if (comptime slot(fields, T)) |i|
                    return if (fields[i] == T) group[i] else &group[i];
            }
            @compileError("missing dependency of type " ++ @typeName(T));
        }
    };
}

// All bindings write to their final address. Callbacks bind into private
// stream fields. Shared values and resources use a dependency-ordered tuple.
fn acquireInto(B: type, scope: anytype, dest: *B.Provides) B.AcquireError!void {
    dest.* = try B.acquire(scope);
}

// Public provide and using take declarations. A Bound instance already holds values.
pub fn declarations(Args: type) []const type {
    const bindings = types.bindings(Args);
    for (bindings) |B| {
        if (!marked(B, .resource)) @compileError("provide and using expect z.value or z.resource declarations");
    }
    return bindings;
}

/// Acquire directly into the final storage and release in reverse order.
pub fn Bindings(comptime bindings: []const type) type {
    const provided = providedTypes(bindings);
    const order = acquisitionOrder(bindings, &provided);
    return struct {
        pub const Storage = @Tuple(&provided);
        pub const AcquireError = blk: {
            var errors: type = error{};
            for (bindings) |B| errors = errors || B.AcquireError;
            break :blk errors;
        };

        pub fn acquire(values: *Storage, scope: anytype) AcquireError!void {
            inline for (order, 0..) |i, n| {
                errdefer releaseBefore(values, scope, n);
                try acquireInto(bindings[i], scope, &values[i]);
            }
        }

        pub fn release(values: *Storage, scope: anytype) void {
            releaseBefore(values, scope, order.len);
        }

        fn releaseBefore(values: *Storage, scope: anytype, comptime n: usize) void {
            inline for (0..n) |offset| {
                const i = order[n - 1 - offset];
                const B = bindings[i];
                if (@hasDecl(B, "release")) B.release(scope, &values[i]);
            }
        }
    };
}

/// Bind callbacks and required fields once. Other fields use their defaults.
pub fn bindFields(scope: anytype, H: type) H {
    const fields = @typeInfo(H).@"struct";
    var handler: H = undefined;
    inline for (fields.field_names, fields.field_types, fields.field_attrs) |name, T, attrs| {
        if (attrs.@"comptime") continue;
        if (comptime marked(T, .bound)) {
            acquireInto(T, scope, &@field(handler, name)) catch unreachable;
        } else {
            @field(handler, name) = attrs.defaultValue(T) orelse scope.get(T);
        }
    }
    return handler;
}

/// Bind the leading parameters once. Trailing arguments come from the operator.
pub fn Bound(comptime f: anytype, comptime arity: usize) type {
    const params = types.parameters(f, arity);
    const n = params.len - arity;
    var leading: [n]type = undefined;
    var keys: []const type = &.{};
    for (params[0..n], 0..) |param, i| {
        const T = types.Concrete(param);
        leading[i] = T;
        if (std.mem.findScalar(type, keys, T) == null) keys = keys ++ [_]type{T};
    }
    const prefix = leading;
    const unique = keys;

    return struct {
        const Self = @This();
        pub const zrx_di: Marker = .bound;
        pub const Provides = Self;
        pub const AcquireError = error{};
        pub const inputs = params[n..].*;
        pub const needs = unique;

        deps: @Tuple(needs),

        pub fn init(scope: anytype) Self {
            return acquire(scope) catch unreachable;
        }

        pub fn acquire(scope: anytype) AcquireError!Self {
            var self: Self = undefined;
            inline for (needs, 0..) |T, i| self.deps[i] = scope.get(T);
            return self;
        }

        pub fn Result(args: []const type) type {
            const Args = @Tuple(prefix ++ args);
            return @TypeOf(@call(.auto, f, types.sample(Args)));
        }

        pub fn call(
            self: *const Self,
            args: anytype,
        ) Result(@typeInfo(@TypeOf(args)).@"struct".field_types) {
            if (prefix.len == needs.len) return @call(.auto, f, self.deps ++ args);

            // One slot per dependency, even when a parameter type repeats.
            var values: @Tuple(&prefix) = undefined;
            inline for (prefix, 0..) |T, i| {
                values[i] = self.deps[comptime providerIndex(needs, T)];
            }
            return @call(.auto, f, values ++ args);
        }
    };
}

/// A constant has the same lifetime as any other binding, with no cleanup.
pub fn value(comptime v: anytype) Constant(v) {
    return .{};
}

fn Constant(comptime v: anytype) type {
    const Result = @TypeOf(v);
    const fallible = @typeInfo(Result) == .error_union;
    return struct {
        pub const zrx_di: Marker = .resource;
        pub const Provides = if (fallible) @typeInfo(Result).error_union.payload else Result;
        pub const AcquireError = if (fallible) @typeInfo(Result).error_union.error_set else error{};
        pub const needs: []const type = &.{};

        pub fn acquire(_: anytype) AcquireError!Provides {
            return v;
        }
    };
}

/// Acquire once per scope. The acquired value is the last argument to release.
/// Both functions can request dependencies before their ordinary arguments.
pub fn resource(comptime open: anytype, comptime close: anytype) Resource(open, close) {
    return .{};
}

fn Resource(comptime open: anytype, comptime close: anytype) type {
    const Open = Bound(open, 0);
    const Close = Bound(close, 1);
    const Result = Open.Result(&.{});
    const T = if (@typeInfo(Result) == .error_union) @typeInfo(Result).error_union.payload else Result;
    const by_ref = Close.inputs[0] == *T or Close.inputs[0] == *const T;
    assert.resource(T, Close, by_ref);

    return struct {
        pub const zrx_di: Marker = .resource;
        pub const Provides = T;
        pub const AcquireError = if (@typeInfo(Result) == .error_union) @typeInfo(Result).error_union.error_set else error{};
        pub const needs = Open.needs ++ Close.needs;

        pub fn acquire(scope: anytype) AcquireError!T {
            const f: Open = .init(scope);
            return f.call(.{});
        }

        pub fn release(scope: anytype, item: *T) void {
            const f: Close = .init(scope);
            f.call(.{if (by_ref) item else item.*});
        }
    };
}

const Marker = enum { bound, resource };

fn marked(T: type, kind: Marker) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "zrx_di") and
        @TypeOf(T.zrx_di) == Marker and T.zrx_di == kind;
}

fn providerIndex(provided: []const type, T: type) usize {
    return std.mem.findScalar(type, provided, T) orelse
        @compileError("missing dependency of type " ++ @typeName(T));
}

fn providedTypes(bindings: []const type) [bindings.len]type {
    var provided: [bindings.len]type = undefined;
    for (bindings, 0..) |B, i| {
        if (!marked(B, .resource) and !marked(B, .bound)) @compileError("expected a binding type");
        const T = B.Provides;
        assert.binding(provided[0..i], T);
        provided[i] = T;
    }
    return provided;
}

// Prefer an exact binding (including pointer-valued resources). Otherwise
// *T and *const T borrow the same T slot used by acquisition and release.
fn slot(provided: []const type, T: type) ?usize {
    if (std.mem.findScalar(type, provided, T)) |i| return i;
    if (@typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one)
        return std.mem.findScalar(type, provided, @typeInfo(T).pointer.child);
    return null;
}

fn acquisitionOrder(bindings: []const type, provided: []const type) []const usize {
    const Set = std.StaticBitSet(bindings.len);
    var ready: Set = .empty;
    var needs: [bindings.len]Set = @splat(.empty);

    // Inherited dependencies are already acquired.
    for (bindings, 0..) |B, i| {
        for (B.needs) |T| {
            if (slot(provided, T)) |j| needs[i].set(j);
        }
    }

    var order: [bindings.len]usize = undefined;
    for (&order) |*next| {
        for (needs, 0..) |required, i| {
            if (ready.isSet(i) or !required.subsetOf(ready)) continue;
            next.* = i;
            ready.set(i);
            break;
        } else assert.resourceCycle();
    }
    const result = order;
    return &result;
}
