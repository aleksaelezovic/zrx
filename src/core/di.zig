//! Scopes own only their local values. A view borrows them along with its ancestors.
const std = @import("std");
const assert = @import("assert.zig");
const Operator = @import("pipe.zig").Operator;
const types = @import("types.zig");

pub const empty: DI(@TypeOf(.{})) = .init(.{});

pub fn DI(Args: type) type {
    return Tree(void, Args, &.{});
}

/// A bare pipe needs no root arguments. A program supplies them at runtime.
pub fn acquire(program: anytype) !if (@TypeOf(program) == Operator) Bare(program) else Root(@TypeOf(program)) {
    var root = if (@TypeOf(program) == Operator)
        Bare(program).init(.{})
    else
        Root(@TypeOf(program)).init(program.args);
    try root.acquire();
    return root;
}

fn Bare(comptime p: Operator) type {
    return Tree(void, @TypeOf(.{}), scopeConfigs(p));
}

fn Root(Program: type) type {
    return Tree(void, @FieldType(Program, "args"), scopeConfigs(Program.inner));
}

pub fn ChildScope(ParentScope: type, Config: type) type {
    return Tree(ParentScope.Ref, @TypeOf(Config.args), scopeConfigs(Config.inner));
}

// Mirror the sequence. An ordinary stage takes no storage. A using starts
// its own tree per item, so this walk stops at that boundary.
fn scopeConfigs(comptime spec: Operator) []const type {
    const stages = if (spec == .sequence) spec.sequence else &[_]Operator{spec};
    var configs: [stages.len]type = @splat(void);
    var found = false;
    for (stages, 0..) |stage, i| {
        if (stage == .provide) {
            configs[i] = stage.provide;
            found = true;
        }
    }
    const result = configs;
    return if (found) &result else &.{};
}

fn Tree(Parent: type, Args: type, comptime configs: []const type) type {
    @setEvalBranchQuota(100_000);
    const bindings = types.bindings(Args);
    const provided = providedTypes(bindings);
    const order = acquisitionOrder(bindings, &provided);

    return struct {
        const Self = @This();
        const ChildScopes = blk: {
            var list: [configs.len]type = undefined;
            for (configs, 0..) |Config, i| list[i] = if (Config == void) void else ChildScope(Self, Config);
            break :blk list;
        };

        values: @Tuple(&provided),
        children: @Tuple(&ChildScopes) = undefined,

        // Make references to ancestors only while borrowing the acquired tree.
        pub const Ref = if (Parent == void) *const Self else View;
        const View = struct {
            parent: Parent,
            local: *const Self,

            pub fn get(self: View, T: type) T {
                if (comptime std.mem.indexOfScalar(type, &provided, T) == null)
                    return self.parent.get(T);
                return self.local.get(T);
            }
        };

        pub fn ref(self: *const Self, parent: Parent) Ref {
            return if (Parent == void) self else .{ .local = self, .parent = parent };
        }

        pub fn child(scope: Ref, comptime i: usize, Config: type) ChildScope(Self, Config).Ref {
            if (i >= configs.len or configs[i] != Config)
                @compileError("provide needs the scope returned by z.di.acquire(program)");
            const local = if (Parent == void) scope else scope.local;
            return local.children[i].ref(scope);
        }

        pub fn get(self: *const Self, T: type) T {
            return self.values[comptime providerIndex(&provided, T)];
        }

        pub fn init(args: Args) Self {
            var self: Self = .{ .values = undefined };
            inline for (bindings, 0..) |B, i| {
                if (comptime !marked(B, .resource)) self.values[i] = args[i];
            }
            return self;
        }

        pub const AcquireError = blk: {
            var errors: type = error{};
            for (order) |i| errors = errors || bindings[i].AcquireError;
            for (ChildScopes) |Child| {
                if (Child != void) errors = errors || Child.AcquireError;
            }
            break :blk errors;
        };

        pub fn acquire(self: *Self) AcquireError!void {
            return self.acquireWith({});
        }

        pub fn release(self: *Self) void {
            self.releaseWith({});
        }

        pub fn acquireWith(self: *Self, parent: Parent) AcquireError!void {
            const scope = self.ref(parent);
            inline for (order, 0..) |i, acquired| {
                errdefer self.releaseResources(scope, acquired);
                self.values[i] = try bindings[i].acquire(scope);
            }
            errdefer self.releaseResources(scope, order.len);

            // Downstream scopes open first. Only later children are live on failure.
            inline for (0..configs.len) |offset| {
                const i = configs.len - 1 - offset;
                if (configs[i] == void) continue;
                errdefer self.releaseChildren(scope, i + 1);
                self.children[i] = .init(configs[i].args);
                try self.children[i].acquireWith(scope);
            }
        }

        pub fn releaseWith(self: *Self, parent: Parent) void {
            const scope = self.ref(parent);
            self.releaseChildren(scope, 0);
            self.releaseResources(scope, order.len);
        }

        fn releaseChildren(self: *Self, scope: Ref, comptime first: usize) void {
            inline for (first..configs.len) |i| {
                if (configs[i] != void) self.children[i].releaseWith(scope);
            }
        }

        fn releaseResources(self: *Self, scope: Ref, comptime acquired: usize) void {
            inline for (0..acquired) |offset| {
                const i = order[acquired - 1 - offset];
                bindings[i].release(scope, self.values[i]);
            }
        }
    };
}

/// Only Bound fields are injected. State keeps its declared defaults.
pub fn bind(scope: anytype, H: type) H {
    const fields = @typeInfo(H).@"struct";
    var handler: H = undefined;
    inline for (fields.field_names, fields.field_types, fields.field_attrs) |name, T, attrs| {
        if (attrs.@"comptime") continue;
        @field(handler, name) = if (comptime marked(T, .bound))
            T.init(scope)
        else
            attrs.defaultValue(T) orelse assert.missingDefault(H, name);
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

        pub fn init(scope: anytype) Self {
            var self: Self = undefined;
            inline for (needs, 0..) |T, i| self.deps[i] = scope.get(T);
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
                values[i] = self.deps[comptime providerIndex(needs, T)];
            }
            return @call(.auto, f, values ++ args);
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
    assert.resource(T, Close);

    return struct {
        pub const zrx_di: Marker = .resource;
        pub const Provides = T;
        pub const AcquireError = if (@typeInfo(Result) == .error_union) @typeInfo(Result).error_union.error_set else error{};
        pub const needs = Open.needs ++ Close.needs;

        fn acquire(scope: anytype) AcquireError!T {
            const f: Open = .init(scope);
            return f.call(.{});
        }

        fn release(scope: anytype, value: T) void {
            const f: Close = .init(scope);
            f.call(.{value});
        }
    };
}

const Marker = enum { bound, resource };

fn marked(T: type, kind: Marker) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "zrx_di") and
        @TypeOf(T.zrx_di) == Marker and T.zrx_di == kind;
}

fn providerIndex(provided: []const type, T: type) usize {
    return std.mem.indexOfScalar(type, provided, T) orelse
        @compileError("missing dependency of type " ++ @typeName(T));
}

fn providedTypes(bindings: []const type) [bindings.len]type {
    var provided: [bindings.len]type = undefined;
    for (bindings, 0..) |B, i| {
        const T = if (marked(B, .resource)) B.Provides else B;
        assert.binding(provided[0..i], T);
        provided[i] = T;
    }
    return provided;
}

fn acquisitionOrder(bindings: []const type, provided: []const type) []const usize {
    const Set = std.StaticBitSet(bindings.len);
    var ready: Set = .empty;
    var needs: [bindings.len]Set = @splat(.empty);

    // Plain values are available from the start. Record prerequisites by slot.
    for (bindings, 0..) |B, i| {
        if (marked(B, .resource)) {
            // Inherited dependencies are already acquired.
            for (B.needs) |T| {
                if (std.mem.indexOfScalar(type, provided, T)) |slot| needs[i].set(slot);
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
