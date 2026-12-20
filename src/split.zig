//! Selection is independent of rejoining. All children terminate, or
//! all emit one common type into a shared continuation.
const std = @import("std");
const core = @import("pipe.zig");
const di = @import("di.zig");
const Join = @import("join.zig").Join;
const Demand = @import("scope.zig").Demand;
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
            for (cases, 0..) |C, i| {
                if (how == .first and C.always and i + 1 < n) @compileError("otherwise must be last");
                checks[i] = if (C.always) void else di.Bound(C.predicate, &.{In});
                if (!C.always and checks[i].Output != bool) @compileError("when expects a bool predicate");
                children[i] = C.Child.Stage(Env, In);
                if (children[i].Output != children[0].Output)
                    @compileError(name ++ " requires all paths to end or all to emit the same type");
                if (di.types(children[i].Tasks(core.Closed)).len != 0) threaded = true;
            }
            const rejoins = children[0].Output != core.End;
            if (threaded and rejoins) @compileError("put task boundaries after the join or terminate every path");
            const Predicates = @Tuple(&checks);
            const Paths = @Tuple(&children);
            const async_paths = threaded;

            return struct {
                const Self = @This();
                pub const Output = di.types(Paths)[0].Output;
                paths: Paths,
                predicates: Predicates,
                live: [n]bool = @splat(true),
                done: bool = false,
                closed: bool = false,
                demands: if (async_paths) [n]Demand else void,
                io: if (async_paths) std.Io else void,

                pub fn init(self: *Self, op: *const Op, env: Env) void {
                    self.* = .{
                        .paths = undefined,
                        .predicates = undefined,
                        .demands = undefined,
                        .io = if (async_paths) di.get(env, std.Io) else {},
                    };
                    inline for (cases, 0..) |C, i| {
                        if (!C.always) self.predicates[i] = .init(env);
                        self.paths[i].init(&op.arms[i].pipe, env);
                    }
                }

                pub fn Tasks(_: type) type {
                    var list: []const type = &.{};
                    for (di.types(Paths)) |P| list = list ++ di.types(P.Tasks(core.Closed));
                    return @Tuple(list);
                }

                pub fn tasks(self: *Self, _: anytype, parent: *Demand) Tasks(core.Closed) {
                    if (!async_paths) return .{};
                    parent.remaining.raw = n;
                    var jobs: Tasks(core.Closed) = undefined;
                    comptime var at = 0;
                    inline for (&self.paths, &self.demands) |*path, *child| {
                        child.* = .{ .parent = parent };
                        inline for (path.tasks(core.Closed{}, child)) |job| {
                            jobs[at] = job;
                            at += 1;
                        }
                    }
                    return jobs;
                }

                fn tail(self: *Self, down: anytype) if (rejoins) Join(Self, Output, @TypeOf(down), .direct) else core.Closed {
                    return if (rejoins) .{ .owner = self, .down = down } else .{};
                }

                pub fn outputStopped(self: *Self) bool {
                    return self.closed;
                }
                pub fn outputDone(self: *Self) void {
                    self.closed = true;
                }
                pub fn outputFailed(self: *Self) void {
                    self.closed = true;
                }

                pub fn push(self: *Self, item: In, down: anytype) !Flow {
                    if (self.done or self.closed) return .done;
                    inline for (cases, 0..) |C, i| {
                        // A stopped first match still owns the item.
                        if (C.always or try self.predicates[i].call(.{item})) {
                            if (self.live[i] and try self.paths[i].push(item, self.tail(down)) == .done) {
                                if (self.closed) return .done;
                                self.live[i] = false;
                                if (async_paths) self.demands[i].withdraw(self.io);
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
                    inline for (&self.paths) |*path| try path.finish(self.tail(down));
                }
            };
        }
    };
}
