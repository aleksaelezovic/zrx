//! Selection is independent of rejoining. Sinks contribute no items.
//! All other paths emit one common type into the same continuation.
const std = @import("std");
const core = @import("pipe.zig");
const di = @import("di.zig");
const runtime = @import("scope.zig");
const Flow = core.Flow;

pub fn branch(pipes: anytype) core.Define(@TypeOf(pipes), Split, .all) {
    return .{ .settings = pipes };
}

pub fn route(cases: anytype) core.Define(@TypeOf(cases), Split, .first) {
    return .{ .settings = cases };
}

pub fn when(comptime test_item: anytype, ops: anytype) Case(test_item, @TypeOf(ops)) {
    return .{ .pipe = ops };
}

pub fn otherwise(ops: anytype) Case(null, @TypeOf(ops)) {
    return .{ .pipe = ops };
}

fn Case(comptime f: anytype, P: type) type {
    return struct {
        pub const predicate = f;
        const always = @TypeOf(f) == @TypeOf(null);
        const Child = P;
        pipe: P,
    };
}

fn Split(In: type, Cases: type, comptime how: enum { all, first }) core.Pipe {
    const cases = di.types(Cases);
    const n = cases.len;
    if (n == 0) @compileError("a split needs at least one pipe");
    const name = if (how == .all) "branch" else "route";
    var children: [n]core.Pipe = undefined;
    var checks: [n]type = undefined;
    var output: type = core.End;
    for (cases, 0..) |C, i| {
        const always = how == .all or C.always;
        if (how == .first and always and i + 1 < n) @compileError("otherwise must be last");
        checks[i] = if (always) void else di.Bound(C.predicate, &.{In});
        if (!always and checks[i].Output != bool) @compileError("when expects a bool predicate");
        children[i] = core.Pipe.bind(if (how == .all) C else C.Child, In);
        const T = children[i].Output;
        if (T != core.End) {
            if (output != core.End and output != T) @compileError(name ++ " expects one output type");
            output = T;
        }
    }
    const pipes = children;
    const async_paths = core.Pipe.anyThreaded(&pipes);
    const Join = core.Connection(n, async_paths);
    const Predicates = @Tuple(&checks);
    const Paths = core.Pipe.States(&pipes);
    const State = struct {
        const Self = @This();
        paths: Paths,
        predicates: Predicates,
        live: [n]bool = @splat(true),
        remaining: usize = n,
        join: Join = .{},
        fork: if (async_paths) runtime.Fork(n) else void,
        demand: if (async_paths) *runtime.Demand else void,
        io: if (async_paths) std.Io else void,

        pub fn init(self: *Self, arms: Cases, env: anytype) void {
            self.* = .{
                .paths = undefined,
                .predicates = undefined,
                .fork = undefined,
                .demand = undefined,
                .io = if (async_paths) di.get(env, std.Io) else {},
            };
            inline for (cases, 0..) |C, i| {
                if (how == .first and !C.always) self.predicates[i] = .init(env);
                core.initState(&self.paths[i], if (how == .all) arms[i] else arms[i].pipe, env);
            }
        }

        pub fn Tasks(Down: type) type {
            var list: []const type = &.{};
            for (pipes) |p| list = list ++ di.types(p.Jobs(Join.Port(Self, Down)));
            return @Tuple(list);
        }

        pub fn tasks(self: *Self, down: anytype, parent: *runtime.Demand) Tasks(@TypeOf(down)) {
            if (!async_paths) return .{};
            self.demand = parent;
            self.fork.init(parent);
            const out = Join.connect(self, down);
            var jobs: Tasks(@TypeOf(down)) = undefined;
            comptime var at = 0;
            inline for (pipes, &self.paths, &self.fork.paths) |p, *path, *child| {
                inline for (p.connect(path, out, child)) |job| {
                    jobs[at] = job;
                    at += 1;
                }
            }
            return jobs;
        }

        pub fn stopInput(self: *Self) void {
            self.demand.withdraw(self.io);
        }

        pub fn push(self: *Self, item: In, down: anytype) !Flow {
            if (self.remaining == 0 or self.join.stopped()) return .done;
            inline for (cases, 0..) |C, i| {
                // A stopped first match still owns the item.
                if (how == .all or C.always or try self.predicates[i].call(.{item})) {
                    if (self.live[i] and try pipes[i].push(&self.paths[i], item, Join.connect(self, down)) == .done) {
                        if (self.join.stopped()) return .done;
                        self.live[i] = false;
                        if (async_paths) self.fork.paths[i].withdraw(self.io);
                        self.remaining -= 1;
                        if (self.remaining == 0) return .done;
                    }
                    if (how == .first) return .more;
                }
            }
            return .more;
        }

        pub fn finish(self: *Self, down: anytype) !void {
            try Join.finishPaths(self, &self.paths, down);
        }
    };
    return .{ .name = name, .Output = output, .threaded = async_paths, .State = State };
}
