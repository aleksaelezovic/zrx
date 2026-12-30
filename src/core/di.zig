//! Typed references into one stable owner. Resource lookup runs at comptime.
const std = @import("std");
const Marker = struct {};
pub const quota = 500_000;

// A local read-only value also hides any mutable pointer from the parent.
fn Family(T: type) type {
    return if (pointer(T)) @typeInfo(T).pointer.child else T;
}

// Tuple dependencies use just the slot. Acquired resources also name their
// owning scope. Both numbers disappear into the generated field accesses.
const Location = struct { scope: usize = 0, slot: usize };

/// Each dependency is looked up at compile time, starting at the requesting
/// scope. A view holds one pointer regardless of how many ancestors exist.
pub fn View(Values: type, comptime scopes: anytype, comptime here: usize, comptime declared: []const type) type {
    return struct {
        pub const zrx_view: Marker = .{};
        pub const scope = here;
        const Storage = opaque {};
        ptr: *align(@alignOf(Values)) Storage,

        pub fn init(values: *Values) @This() {
            return .{ .ptr = @ptrCast(values) };
        }

        // Compute one name lookup per (requesting scope, type). A struct
        // with many fields need not evaluate all ancestor walks together.
        fn find(T: type) ?Location {
            return struct {
                const location = search(T);
            }.location;
        }

        fn search(T: type) ?Location {
            var at: ?usize = here;
            const family = Family(T);
            while (at) |i| {
                var shadowed = false;
                for (scopes[i].members, 0..) |B, j| {
                    if (B.Provides == T) return .{ .scope = i, .slot = j };
                    if (Family(B.Provides) == family) shadowed = true;
                }
                if (shadowed) return null;
                at = scopes[i].parent;
            }
            return null;
        }

        fn Pointer(comptime pos: Location) type {
            const B = scopes[pos.scope].members[pos.slot];
            return if (B.writable) *B.Provides else *const B.Provides;
        }

        fn ref(self: @This(), comptime pos: Location) Pointer(pos) {
            const values: *Values = @ptrCast(self.ptr);
            return &values[pos.scope][pos.slot];
        }

        fn hidden(T: type) bool {
            if (find(T) != null) return false;
            for (declared) |B| if (B.Provides == T) return true;
            return false;
        }
    };
}

fn locate(D: type, T: type) ?Location {
    if (view(D)) return D.find(T);
    const types = @typeInfo(Env(D)).@"struct".field_types;
    const i = std.mem.findScalar(type, types, T) orelse return null;
    return .{ .slot = i };
}

pub fn has(D: type, T: type) bool {
    return locate(D, T) != null;
}

fn view(D: type) bool {
    return @typeInfo(D) == .@"struct" and @hasDecl(D, "zrx_view") and @TypeOf(D.zrx_view) == Marker;
}

pub fn Env(D: type) type {
    const T = if (@typeInfo(D) == .pointer and @typeInfo(D).pointer.size == .one) @typeInfo(D).pointer.child else D;

    comptime {
        if (@typeInfo(T) != .@"struct" or !@typeInfo(T).@"struct".is_tuple)
            @compileError("pass a dependency tuple or the result of acquire()");
    }

    return T;
}

pub fn keys(E: type) []const type {
    const types = @typeInfo(E).@"struct".field_types;

    comptime {
        for (types, 0..) |T, i| {
            if (std.mem.findScalar(type, types[0..i], T)) |j|
                @compileError(std.fmt.comptimePrint("duplicate dependency {s} in slots {d} and {d}. Supply one value per type or use distinct role types", .{ @typeName(T), j, i }));
        }
    }

    return types;
}

// The same tree constructs a value at runtime and records its resource
// edges at comptime, including those inside nested aggregate arguments.
pub const Plan = union(enum) {
    slot: Location,
    borrow: Location,
    fields: []const ?Plan,

    pub fn collect(comptime self: Plan, bits: anytype, comptime local_scope: usize) void {
        switch (self) {
            .slot, .borrow => |i| if (i.scope == local_scope) bits.set(i.slot),
            .fields => |children| for (children) |child| {
                if (child) |p| p.collect(bits, local_scope);
            },
        }
    }

    fn build(comptime self: Plan, T: type, deps: anytype) T {
        const is_view = comptime view(@TypeOf(deps));
        if (comptime self == .slot) return if (is_view) deps.ref(self.slot).* else deps[self.slot.slot];
        if (comptime self == .borrow) return if (is_view) deps.ref(self.borrow) else &deps[self.borrow.slot];
        const s = @typeInfo(T).@"struct";
        var result: T = undefined;
        inline for (s.field_names, s.field_types, s.field_attrs, self.fields) |name, F, attrs, child| {
            if (attrs.@"comptime") continue;
            @field(result, name) = if (comptime child) |p| p.build(F, deps) else attrs.defaultValue(F).?;
        }
        return result;
    }
};

// Only used under @TypeOf. Preserve the exact argument type for generic
// handlers (including error unions) and the actual pointer type of a field.
fn sample(T: type) T {
    unreachable;
}

fn Ref(D: type, comptime pos: Location) ?type {
    if (view(D)) return D.Pointer(pos);
    if (@typeInfo(D) != .pointer) return null;
    return @TypeOf(&sample(D)[pos.slot]);
}

fn pointer(T: type) bool {
    if (@typeInfo(T) != .pointer) return false;
    const p = @typeInfo(T).pointer;
    return p.size == .one and (T == *p.child or T == *const p.child);
}

fn failure(comptime path: []const u8, comptime message: []const u8) noreturn {
    @compileError("inject " ++ path ++ " — " ++ message);
}

/// Build a new T from its fields. Only the fields can come from deps.
pub fn Fresh(T: type) type {
    return struct { value: T };
}

pub fn resolve(T: type, D: type, path: []const u8, stack: []const type) Plan {
    // Match the exact wrapper type before considering any supplied values.
    if (@typeInfo(T) == .@"struct") {
        const members = @typeInfo(T).@"struct".field_types;
        if (members.len == 1 and T == Fresh(members[0])) {
            const U = members[0];
            return .{ .fields = &.{fields(U, D, @typeName(U), stack)} };
        }
    }

    if (locate(D, T)) |i| return .{ .slot = i };
    if (pointer(T)) {
        const U = @typeInfo(T).pointer.child;
        const read = T == *const U;
        const direct = if (read) locate(D, *U) else null;
        if (locate(D, U)) |i| {
            if (Ref(D, i)) |P| {
                if (direct != null) failure(path, "both " ++ @typeName(U) ++ " and " ++ @typeName(*U) ++ " can supply " ++ @typeName(T) ++ ". Use separate role types");
                if (P == T or (read and P == *U)) return .{ .borrow = i };
                failure(path, "read-only " ++ @typeName(U) ++ ". Request *const " ++ @typeName(U) ++ " or provide " ++ @typeName(*U));
            }
            if (direct == null) failure(path, "cannot borrow " ++ @typeName(U) ++ " from a tuple passed by value. Pass a pointer to stable storage");
        }
        if (direct) |i| return .{ .slot = i };
        if (!read and locate(D, *const U) != null)
            failure(path, "cannot convert *const " ++ @typeName(U) ++ " to " ++ @typeName(T) ++ ". Request *const " ++ @typeName(U) ++ " or pass a mutable pointer");
    }
    // An out-of-scope resource cannot be recreated through field defaults.
    if (view(D) and (D.hidden(T) or (pointer(T) and D.hidden(@typeInfo(T).pointer.child))))
        failure(path, @typeName(T) ++ " is outside this app. Declare the provider here or in a common ancestor");
    return fields(T, D, path, stack);
}

fn fields(T: type, D: type, path: []const u8, stack: []const type) Plan {
    comptime {
        if (std.mem.findScalar(type, stack, T) != null)
            failure(path, "cyclic dependency on " ++ @typeName(T) ++ ". Supply an existing value to break the cycle");
        if (@typeInfo(T) != .@"struct") {
            if (stack.len > 1 and !@typeInfo(stack[stack.len - 1]).@"struct".is_tuple) {
                const parent = @typeName(stack[stack.len - 1]);
                failure(path, "cannot construct " ++ parent ++ " because " ++ @typeName(T) ++ " is missing. Supply " ++ parent ++ " or its required fields in this scope");
            }
            if (@typeInfo(T) == .optional) failure(path, "missing " ++ @typeName(T) ++ ". Supply a typed optional, including null, or give the field a local default");
            failure(path, "missing " ++ @typeName(T) ++ ". Supply it here or in a parent app");
        }
    }

    const s = @typeInfo(T).@"struct";
    var children: [s.field_types.len]?Plan = @splat(null);
    for (s.field_names, s.field_types, s.field_attrs, 0..) |name, F, attrs, i| {
        if (attrs.@"comptime" or attrs.default_value_ptr != null) continue;
        children[i] = resolve(F, D, path ++ "." ++ name, stack ++ [_]type{T});
    }
    const result = children;
    return .{ .fields = &result };
}

/// Resolve a value or recursively build a struct from its required fields.
/// Borrowing a tuple slot requires a pointer to the caller's tuple.
pub fn inject(T: type, deps: anytype) T {
    @setEvalBranchQuota(quota);
    const D = @TypeOf(deps);

    comptime {
        if (!view(D)) _ = keys(Env(D));
    }

    const plan = comptime resolve(T, D, @typeName(T), &.{});
    return plan.build(T, deps);
}

/// Bind the leading parameters once. Trailing arguments come from the operator.
pub fn Bound(comptime f: anytype, comptime arity: usize) type {
    comptime {
        if (@typeInfo(@TypeOf(f)) != .@"fn")
            @compileError("expected a handler function with trailing data parameters");
        const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
        if (params.len < arity)
            @compileError("handler has too few data parameters");
        for (params[0 .. params.len - arity]) |param| {
            if (param == null)
                @compileError("give leading dependency parameters a concrete type");
        }
    }

    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    const n = params.len - arity;
    var leading: [n]type = undefined;
    var distinct: []const type = &.{};
    for (params[0..n], 0..) |param, i| {
        const T = param.?;
        leading[i] = T;
        if (std.mem.findScalar(type, distinct, T) == null) distinct = distinct ++ [_]type{T};
    }
    const prefix = leading;
    const unique = distinct;

    return struct {
        const Self = @This();
        pub const inputs = params[n..].*;
        pub const needs = unique;

        deps: @Tuple(needs),

        pub fn Result(args: []const type) type {
            const Args = @Tuple(prefix ++ args);
            return @TypeOf(@call(.auto, f, sample(Args)));
        }

        pub fn call(
            self: *const Self,
            args: anytype,
        ) Result(@typeInfo(@TypeOf(args)).@"struct".field_types) {
            if (prefix.len == needs.len) return @call(.auto, f, self.deps ++ args);

            // One slot per dependency, even when a parameter type repeats.
            var values: @Tuple(&prefix) = undefined;
            inline for (prefix, 0..) |T, i| {
                values[i] = self.deps[comptime std.mem.findScalar(type, needs, T).?];
            }
            return @call(.auto, f, values ++ args);
        }
    };
}
