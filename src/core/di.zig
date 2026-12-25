//! Each scope owns its local bindings and inherits the rest from its parent.
const std = @import("std");
const assert = @import("assert.zig");

/// Pass &z.empty_di when driving a pipe manually without dependencies.
pub const empty: DI(@TypeOf(.{})) = .init(.{});

/// Manual execution owns the resource lifetime. Call acquire once after init,
/// then release once after finalizing every pipe that borrows these values.
/// A failed acquire already releases all successfully acquired resources.
pub fn DI(Bindings: type) type {
    return Scope(void, Bindings);
}

/// Local values shadow their parent's values. Only local resources are owned.
pub fn Scope(Parent: type, Bindings: type) type {
    @setEvalBranchQuota(100_000);
    const bindings = assert.bindings(Bindings);
    const types = providedTypes(bindings);
    const order = acquisitionOrder(bindings, &types);

    return struct {
        const Self = @This();

        parent: Parent,
        values: @Tuple(&types),

        // Slots for resources stay uninitialized until their dependencies are ready.
        pub fn init(inputs: Bindings) Self {
            return initWithParent({}, inputs);
        }

        fn initWithParent(parent: Parent, inputs: Bindings) Self {
            var self: Self = .{ .parent = parent, .values = undefined };
            inline for (bindings, 0..) |B, i| {
                if (comptime !marked(B, .resource)) self.values[i] = inputs[i];
            }
            return self;
        }

        // An output type can depend on these errors before any dependencies are bound.
        pub const AcquireError = blk: {
            var errors: type = error{};
            for (order) |i| errors = errors || bindings[i].AcquireError;
            break :blk errors;
        };

        pub fn acquire(self: *Self) AcquireError!void {
            inline for (order, 0..) |i, n| {
                self.values[i] = bindings[i].acquire(self) catch |err| {
                    self.releaseFirst(n);
                    return err;
                };
            }
        }

        pub fn release(self: *Self) void {
            self.releaseFirst(order.len);
        }

        fn releaseFirst(self: *Self, comptime n: usize) void {
            inline for (0..n) |offset| {
                const i = order[n - 1 - offset];
                bindings[i].release(self, self.values[i]);
            }
        }

        pub fn get(self: *const Self, T: type) T {
            if (comptime Parent != void and std.mem.indexOfScalar(type, &types, T) == null)
                return self.parent.get(T);
            return self.values[comptime assert.provider(&types, T)];
        }

        /// Only Bound fields are injected. State keeps its declared defaults.
        pub fn bind(self: *const Self, H: type) H {
            const fields = @typeInfo(H).@"struct";
            var handler: H = undefined;
            inline for (fields.field_names, fields.field_types, fields.field_attrs) |name, T, attrs| {
                if (attrs.@"comptime") continue;
                @field(handler, name) = if (comptime marked(T, .bound))
                    T.init(self)
                else
                    attrs.defaultValue(T) orelse assert.missingDefault(H, name);
            }
            return handler;
        }
    };
}

/// Bind the leading parameters once. Trailing arguments come from the operator.
pub fn Bound(comptime f: anytype, comptime arity: usize) type {
    const params = assert.handler(f, arity);
    const n = params.len - arity;
    var leading: [n]type = undefined;
    var keys: []const type = &.{};
    for (params[0..n], 0..) |param, i| {
        const T = assert.concrete(param);
        leading[i] = T;
        if (std.mem.indexOfScalar(type, keys, T) == null) keys = keys ++ [_]type{T};
    }
    const prefix = leading;
    const unique = keys;

    return struct {
        const Self = @This();
        pub const zrx_di: Marker = .bound;
        pub const inputs = params[n..].*;
        pub const needs = unique;

        deps: @Tuple(needs),

        pub fn init(di: anytype) Self {
            var self: Self = undefined;
            inline for (needs, 0..) |T, i| self.deps[i] = di.get(T);
            return self;
        }

        pub fn Result(args: []const type) type {
            const Args = @Tuple(prefix ++ args);
            return @TypeOf(@call(.auto, f, @as(Args, undefined)));
        }

        pub fn call(
            self: *const Self,
            args: anytype,
        ) Result(@typeInfo(@TypeOf(args)).@"struct".field_types) {
            if (prefix.len == needs.len) return @call(.auto, f, self.deps ++ args);

            // One slot per dependency, even when a parameter type repeats.
            var values: @Tuple(&prefix) = undefined;
            inline for (prefix, 0..) |T, i| {
                values[i] = self.deps[comptime assert.provider(needs, T)];
            }
            return @call(.auto, f, values ++ args);
        }
    };
}

pub fn acquire(parent: anytype, inputs: anytype) !Scope(@TypeOf(parent), @TypeOf(inputs)) {
    var scope = Scope(@TypeOf(parent), @TypeOf(inputs)).initWithParent(parent, inputs);
    try scope.acquire();
    return scope;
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
    assert.resource(T, Close);

    return struct {
        pub const zrx_di: Marker = .resource;
        pub const Provides = T;
        pub const AcquireError = if (@typeInfo(Result) == .error_union) @typeInfo(Result).error_union.error_set else error{};
        pub const needs = Open.needs ++ Close.needs;

        fn acquire(di: anytype) AcquireError!T {
            const f: Open = .init(di);
            return f.call(.{});
        }

        fn release(di: anytype, value: T) void {
            const f: Close = .init(di);
            f.call(.{value});
        }
    };
}

const Marker = enum { bound, resource };

fn marked(T: type, kind: Marker) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "zrx_di") and
        @TypeOf(T.zrx_di) == Marker and T.zrx_di == kind;
}

fn providedTypes(bindings: []const type) [bindings.len]type {
    var types: [bindings.len]type = undefined;
    for (bindings, 0..) |B, i| {
        const T = if (marked(B, .resource)) B.Provides else B;
        assert.binding(types[0..i], T);
        types[i] = T;
    }
    return types;
}

fn acquisitionOrder(bindings: []const type, types: []const type) []const usize {
    const Set = std.StaticBitSet(bindings.len);
    var ready: Set = .empty;
    var needs: [bindings.len]Set = @splat(.empty);

    // Plain values are available from the start. Record prerequisites by slot.
    for (bindings, 0..) |B, i| {
        if (marked(B, .resource)) {
            // Inherited dependencies are already acquired.
            for (B.needs) |T| {
                if (std.mem.indexOfScalar(type, types, T)) |slot| needs[i].set(slot);
            }
        } else {
            ready.set(i);
        }
    }

    // Repeatedly choose the first resource whose dependencies are all ready.
    var order: [bindings.len - ready.count()]usize = undefined;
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
