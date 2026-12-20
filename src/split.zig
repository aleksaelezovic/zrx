//! Selection is independent of rejoining. Sinks contribute no items.
//! All other paths emit one common type into the same continuation.
const std = @import("std");
const core = @import("pipe.zig");
const di = @import("di.zig");
const runtime = @import("scope.zig");
const Flow = core.Flow;

pub fn branch(pipes: anytype) Split(.all, Arms(@TypeOf(pipes))) {
    var arms: Arms(@TypeOf(pipes)) = undefined;
    inline for (pipes, 0..) |p, i| arms[i] = otherwise(p);
    return .{ .arms = arms };
}

fn Arms(Pipes: type) type {
    const types = di.types(Pipes);
    var arms: [types.len]type = undefined;
    for (types, &arms) |P, *A| A.* = Case(null, core.Of(P));
    return @Tuple(&arms);
}

pub fn route(cases: anytype) Split(.first, @TypeOf(cases)) {
    return .{ .arms = cases };
}

pub fn when(comptime test_item: anytype, ops: anytype) Case(test_item, core.Of(@TypeOf(ops))) {
    return .{ .pipe = core.normalize(ops) };
}

pub fn otherwise(ops: anytype) Case(null, core.Of(@TypeOf(ops))) {
    return .{ .pipe = core.normalize(ops) };
}

fn Case(comptime f: anytype, P: type) type {
    return struct {
        pub const predicate = f;
        const always = @TypeOf(f) == @TypeOf(null);
        const Child = P;
        pipe: P,
    };
}

fn Split(comptime how: enum { all, first }, Cases: type) type {
    const cases = di.types(Cases);
    const n = cases.len;
    if (n == 0) @compileError("a split needs at least one pipe");
    return struct {
        const Op = @This();
        pub const name = if (how == .all) "branch" else "route";
        pub const selection = how;
        arms: @Tuple(cases),

        pub fn Stage(Env: type, In: type) type {
            var children: [n]type = undefined;
            var checks: [n]type = undefined;
            var threaded = false;
            var output: type = core.End;
            for (cases, 0..) |C, i| {
                if (how == .first and C.always and i + 1 < n) @compileError("otherwise must be last");
                checks[i] = if (C.always) void else di.Bound(C.predicate, &.{In});
                if (!C.always and checks[i].Output != bool) @compileError("when expects a bool predicate");
                children[i] = C.Child.Stage(Env, In);
                const T = children[i].Output;
                if (T != core.End) {
                    if (output != core.End and output != T) @compileError(name ++ " expects one output type");
                    output = T;
                }
                if (di.types(core.Jobs(children[i], core.Closed)).len != 0) threaded = true;
            }
            const Join = core.Connection(n, threaded);
            const Result = output;
            const Predicates = @Tuple(&checks);
            const Paths = @Tuple(&children);
            const async_paths = threaded;

            return struct {
                const Self = @This();
                pub const Input = In;
                pub const Output = Result;
                pub const owns_tail = true;
                paths: Paths,
                predicates: Predicates,
                live: [n]bool = @splat(true),
                done: bool = false,
                join: Join = .{},
                fork: if (async_paths) runtime.Fork(n) else void,
                demand: if (async_paths) *runtime.Demand else void,
                io: if (async_paths) std.Io else void,

                pub fn init(self: *Self, op: *const Op, env: Env) void {
                    self.* = .{
                        .paths = undefined,
                        .predicates = undefined,
                        .fork = undefined,
                        .demand = undefined,
                        .io = if (async_paths) di.get(env, std.Io) else {},
                    };
                    inline for (cases, 0..) |C, i| {
                        if (!C.always) self.predicates[i] = .init(env);
                        core.initState(&self.paths[i], &op.arms[i].pipe, env);
                    }
                }

                pub fn Tasks(Down: type) type {
                    var list: []const type = &.{};
                    for (di.types(Paths)) |P| list = list ++ di.types(core.Jobs(P, Join.Port(Self, Down)));
                    return @Tuple(list);
                }

                pub fn tasks(self: *Self, down: anytype, parent: *runtime.Demand) Tasks(@TypeOf(down)) {
                    if (!async_paths) return .{};
                    self.demand = parent;
                    self.fork.init(parent);
                    const out = Join.connect(self, down);
                    var jobs: Tasks(@TypeOf(down)) = undefined;
                    comptime var at = 0;
                    inline for (&self.paths, &self.fork.paths) |*path, *child| {
                        inline for (core.connect(path, out, child)) |job| {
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
                    if (self.done or self.join.stopped()) return .done;
                    inline for (cases, 0..) |C, i| {
                        // A stopped first match still owns the item.
                        if (C.always or try self.predicates[i].call(.{item})) {
                            if (self.live[i] and try self.paths[i].push(item, Join.connect(self, down)) == .done) {
                                if (self.join.stopped()) return .done;
                                self.live[i] = false;
                                if (async_paths) self.fork.paths[i].withdraw(self.io);
                                if (std.mem.indexOfScalar(bool, &self.live, true) == null) {
                                    self.done = true;
                                    return .done;
                                }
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
        }
    };
}
