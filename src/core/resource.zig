//! A resource is a type. A leaf and a composition have the same owner API.
//! The owner stays put until release. No resource depends on the stream module.
const std = @import("std");
const di = @import("di.zig");

/// Declare a required external value supplied to acquire or app.run.
pub fn input(T: type) type {
    return Group(&.{struct {
        pub const Provides = T;
        pub const external = true;
        pub const writable = false;
        pub const needs: []const type = &.{};
        pub const Error = error{};
    }});
}

/// A compile-time constant with a read-only slot.
pub fn value(comptime v: anytype) type {
    const T = @TypeOf(v);

    comptime {
        if (T == comptime_int or T == comptime_float)
            @compileError("give the constant a concrete type");
    }

    return Leaf(false, struct {
        fn get() T {
            return v;
        }
    }.get, null);
}

fn parameters(comptime f: anytype) []const type {
    comptime {
        if (@typeInfo(@TypeOf(f)) != .@"fn")
            @compileError("resource expects an acquire function and a release function or null");
        for (@typeInfo(@TypeOf(f)).@"fn".param_types) |param| {
            if (param == null)
                @compileError("use concrete resource parameters");
        }
    }

    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    var types: [params.len]type = undefined;
    for (params, &types) |p, *T| T.* = p.?;
    const result = types;
    return &result;
}

/// acquire(dependencies...) T or E!T. release(dependencies..., value or *value) void.
pub fn resource(comptime acquire_fn: anytype, comptime release_fn: anytype) type {
    return Leaf(true, acquire_fn, release_fn);
}

fn Leaf(comptime mutable: bool, comptime acquire_fn: anytype, comptime release_fn: anytype) type {
    const args = parameters(acquire_fn);
    const Result = @typeInfo(@TypeOf(acquire_fn)).@"fn".return_type.?;
    const fallible = @typeInfo(Result) == .error_union;
    const T = if (fallible) @typeInfo(Result).error_union.payload else Result;
    const releases = @TypeOf(release_fn) != @TypeOf(null);
    const end: []const type = if (releases) parameters(release_fn) else &.{};
    const by_ref = releases and end.len != 0 and (end[end.len - 1] == *T or end[end.len - 1] == *const T);

    comptime {
        if (T == void)
            @compileError("acquire must return a resource");
        if (releases and (end.len == 0 or (!by_ref and end[end.len - 1] != T) or
            @typeInfo(@TypeOf(release_fn)).@"fn".return_type != void))
            @compileError("release must end in the resource or its pointer and return void");
    }

    const cleanup: []const type = if (releases) end[0 .. end.len - 1] else &.{};
    return Group(&.{struct {
        pub const Provides = T;
        pub const external = false;
        pub const writable = mutable;
        pub const needs = args ++ cleanup;
        pub const Error = if (fallible) @typeInfo(Result).error_union.error_set else error{};

        fn acquire(deps: anytype) Error!T {
            var values: @Tuple(args) = undefined;
            inline for (args, 0..) |U, j| values[j] = di.inject(U, deps);
            return @call(.auto, acquire_fn, values);
        }

        fn release(deps: anytype, slot: *T) void {
            if (!releases) return;
            var values: @Tuple(cleanup) = undefined;
            inline for (cleanup, 0..) |U, j| values[j] = di.inject(U, deps);
            @call(.auto, release_fn, values ++ .{if (by_ref) slot else slot.*});
        }
    }});
}

// A group merges providers. Only the caller that owns a scope assigns its parent.
pub const Scope = struct { members: []const type, parent: ?usize = null };
const Mark = struct {};

fn Group(comptime members: []const type) type {
    return Bundle(&.{.{ .members = members }});
}

pub fn isResource(comptime part: anytype) bool {
    return @TypeOf(part) == type and @typeInfo(part) == .@"struct" and
        @hasDecl(part, "zrx_resource") and @TypeOf(part.zrx_resource) == Mark;
}

/// Merge nested groups into a single scope. Order is determined at acquisition.
pub fn resources(comptime parts: anytype) type {
    @setEvalBranchQuota(di.quota);

    comptime {
        for (parts) |R| {
            if (!isResource(R))
                @compileError("resources expects resource declarations");
        }
    }

    var members: []const type = &.{};
    for (parts) |R| members = members ++ R.leaves;
    return Group(members);
}

const Step = struct { scope: usize, slot: usize };

pub fn Bundle(comptime scopes: []const Scope) type {
    @setEvalBranchQuota(di.quota);

    comptime {
        for (scopes) |scope| {
            for (scope.members, 0..) |b, i| {
                for (scope.members[0..i]) |prior| {
                    if (b.Provides == prior.Provides)
                        @compileError("duplicate dependency " ++ @typeName(b.Provides) ++ " in one scope. Declare a single provider here or move one into a child app");
                }
            }
        }
    }

    var all: []const type = &.{};
    for (scopes) |scope| all = all ++ scope.members;
    const declared = all;
    return struct {
        pub const zrx_resource: Mark = .{};
        pub const leaves = if (scopes.len == 1) scopes[0].members else @compileError("a multi-scope plan is private to the owner");
        pub const scope_count = scopes.len;
        pub const Error = blk: {
            var E: type = error{};
            for (declared) |B| E = E || B.Error;
            break :blk E;
        };
        const Slots = blk: {
            var types: [scopes.len]type = undefined;
            for (scopes, &types) |scope, *T| {
                var values: [scope.members.len]type = undefined;
                for (scope.members, &values) |B, *U| U.* = B.Provides;
                T.* = @Tuple(&values);
            }
            break :blk types;
        };
        const Values = @Tuple(&Slots);
        fn View(comptime scope: usize) type {
            return di.View(Values, scopes, scope, declared);
        }

        // Do not force a dependency check until the enclosing app is known.
        const steps = blk: {
            @setEvalBranchQuota(di.quota);
            var list: [declared.len]Step = undefined;
            var n: usize = 0;
            for (scopes, 0..) |s, i| {
                for (plan(s.members, View(i))) |slot| {
                    list[n] = .{ .scope = i, .slot = slot };
                    n += 1;
                }
            }
            break :blk list;
        };
        const Self = @This();
        pub const Deps = View(0);
        values: Values = undefined,

        // Only an owner chooses a view. Each consumer receives one handle
        // with its scope baked into the type.
        pub fn view(self: *Self, comptime scope: usize) View(scope) {
            return View(scope).init(&self.values);
        }

        /// Keep the owner at this address until release. Failure unwinds the
        /// acquired prefix, so only defer release after a successful acquire.
        pub fn acquire(self: *Self, inputs: anytype) Error!Deps {
            @setEvalBranchQuota(di.quota);
            const keys = comptime di.keys(di.Env(@TypeOf(inputs)));

            comptime {
                for (keys) |T| {
                    for (declared) |B| {
                        if (B.external and B.Provides == T) break;
                    } else @compileError("undeclared input " ++ @typeName(T));
                }
                for (declared) |B| {
                    if (B.external and std.mem.findScalar(type, keys, B.Provides) == null)
                        @compileError("missing external input " ++ @typeName(B.Provides));
                }
            }

            inline for (steps, 0..) |step, n| {
                const B = scopes[step.scope].members[step.slot];
                const dest = &self.values[step.scope][step.slot];
                if (B.external) {
                    const j = comptime std.mem.findScalar(type, keys, B.Provides).?;
                    dest.* = inputs[j];
                } else {
                    dest.* = B.acquire(self.view(step.scope)) catch |err| {
                        self.releasePrefix(n);
                        return err;
                    };
                }
            }
            return self.view(0);
        }

        pub fn release(self: *Self) void {
            self.releasePrefix(steps.len);
        }

        fn releasePrefix(self: *Self, comptime n: usize) void {
            inline for (0..n) |j| {
                const step = steps[n - j - 1];
                const B = scopes[step.scope].members[step.slot];
                if (!B.external) B.release(self.view(step.scope), &self.values[step.scope][step.slot]);
            }
        }
    };
}

// Parents are already acquired. Only local dependencies constrain this
// ordering. Pick the first ready member to break ties deterministically.
fn plan(comptime members: []const type, Deps: type) [members.len]usize {
    @setEvalBranchQuota(di.quota);
    const Set = std.StaticBitSet(members.len);
    var edges: [members.len]Set = @splat(.empty);
    for (members, 0..) |B, i| {
        for (B.needs) |T| di.resolve(T, Deps, @typeName(B.Provides) ++ " requires " ++ @typeName(T), &.{}).collect(&edges[i], Deps.scope);
    }
    var ready: Set = .empty;
    var order: [members.len]usize = undefined;
    for (&order) |*next| {
        for (edges, 0..) |deps, i| {
            if (ready.isSet(i) or !deps.subsetOf(ready)) continue;
            ready.set(i);
            next.* = i;
            break;
        } else {
            var i: usize = 0;
            while (ready.isSet(i)) i += 1;
            var path: []const usize = &.{};
            while (std.mem.findScalar(usize, path, i) == null) {
                path = path ++ [_]usize{i};
                for (0..members.len) |j| if (edges[i].isSet(j) and !ready.isSet(j)) {
                    i = j;
                    break;
                };
            }
            var message: []const u8 = "cyclic resources ";
            for (path[std.mem.findScalar(usize, path, i).?..]) |j| message = message ++ @typeName(members[j].Provides) ++ " -> ";
            @compileError(message ++ @typeName(members[i].Provides) ++ ". Supply one member as an input to break the cycle");
        }
    }
    return order;
}
