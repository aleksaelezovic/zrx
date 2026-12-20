//! `branch` gives an item to every path, `route` to the first case that
//! matches. Who receives is independent of where the paths lead: a path
//! that ends in a sink contributes no items, and the others emit one type
//! into the pipe that follows.
const std = @import("std");
const core = @import("pipe.zig");
const di = @import("di.zig");
const scope = @import("scope.zig");
const Input = @import("join.zig").Input;
const Flow = core.Flow;
const Meta = core.Meta;

pub fn branch(paths: anytype) core.Pipe(@TypeOf(paths), split, .all) {
    return .{ .settings = paths };
}

pub fn route(cases: anytype) core.Pipe(@TypeOf(cases), split, .first) {
    return .{ .settings = cases };
}

pub fn when(comptime predicate: anytype, ops: anytype) Case(predicate, @TypeOf(ops)) {
    return .{ .pipe = ops };
}

pub fn otherwise(ops: anytype) Case(null, @TypeOf(ops)) {
    return .{ .pipe = ops };
}

/// A case of a route. It is no pipe: alone it would be `filter`.
fn Case(comptime f: anytype, P: type) type {
    return struct {
        pub const zrx_case = {};
        const predicate = f;
        const always = @TypeOf(f) == @TypeOf(null);
        const Child = P;
        pipe: P,
    };
}

fn split(In: type, Cases: type, comptime how: enum { all, first }) Meta {
    const name = if (how == .all) "branch" else "route";
    if (!di.isTuple(Cases) or di.types(Cases).len == 0)
        @compileError(name ++ " expects a tuple of at least one " ++ (if (how == .all) "pipe" else "case") ++ ", found " ++ @typeName(Cases));
    const cases = di.types(Cases);
    const n = cases.len;
    var children: [n]Meta = undefined;
    var checks: [n]type = undefined;
    var output: type = core.End;
    for (cases, 0..) |C, i| {
        const is_case = @typeInfo(C) == .@"struct" and @hasDecl(C, "zrx_case");
        if (how == .first and !is_case) @compileError("route expects cases: wrap each pipe in when(predicate, pipe) or otherwise(pipe)");
        if (how == .all and is_case) @compileError("branch gives every path each item: use route for when and otherwise");
        const always = how == .all or C.always;
        if (how == .first and always and i + 1 < n) @compileError("otherwise takes every item, so no case after it is reached: put it last");
        checks[i] = if (always) void else di.Bound(C.predicate, &.{In});
        if (!always and checks[i].Output != bool)
            @compileError("when expects a predicate that returns bool, found one that returns " ++ @typeName(checks[i].Output));
        children[i] = Meta.of(if (how == .all) C else C.Child, In);
        const T = children[i].Output;
        if (T != core.End) {
            if (output != core.End and output != T)
                @compileError(name ++ " expects its paths to emit one type, found " ++ @typeName(output) ++ " and " ++ @typeName(T));
            output = T;
        }
    }
    const metas = children;
    const spawns = core.anySpawns(&metas);
    const Join = Input(n, spawns);
    const Tests = @Tuple(&checks);
    const State = struct {
        const Self = @This();
        paths: core.States(&metas),
        tests: Tests,
        /// The paths that have not been finished.
        open: [n]bool = @splat(true),
        live: usize = n,
        join: Join = .{},
        fork: if (spawns) scope.Fork(n) else void,
        demand: if (spawns) *scope.Demand else void,
        io: if (spawns) std.Io else void,

        pub fn init(self: *Self, arms: Cases, env: anytype) void {
            self.* = .{
                .paths = undefined,
                .tests = undefined,
                .fork = undefined,
                .demand = undefined,
                .io = if (spawns) di.get(env, std.Io) else {},
            };
            inline for (cases, 0..) |C, i| {
                if (how == .first and !C.always) self.tests[i] = .init(env);
                core.initState(&self.paths[i], if (how == .all) arms[i] else arms[i].pipe, env);
            }
        }

        pub fn push(self: *Self, item: In, down: anytype) !Flow {
            if (self.live == 0 or self.join.stopped()) return .done;
            const out = Join.connect(self, down);
            inline for (cases, 0..) |C, i| {
                if (how == .all or C.always or try self.tests[i].call(.{item})) {
                    // A case that is done still owns the items it matches.
                    if (self.open[i] and try self.paths[i].push(item, out) == .done) {
                        if (self.join.stopped()) return .done;
                        // Done of its own accord: its input ends here.
                        try self.close(i, out);
                        // What it emitted at its end may have been the
                        // last thing the pipe after this one wanted.
                        if (self.live == 0 or self.join.stopped()) return .done;
                    }
                    if (how == .first) return .more;
                }
            }
            return .more;
        }

        fn close(self: *Self, comptime i: usize, out: anytype) !void {
            self.open[i] = false;
            self.live -= 1;
            if (spawns) self.fork.paths[i].withdraw(self.io);
            try core.finishState(&self.paths[i], out);
        }

        pub fn finish(self: *Self, down: anytype) !void {
            const out = Join.connect(self, down);
            inline for (&self.paths, 0..) |*path, i| {
                if (self.open[i]) {
                    self.open[i] = false;
                    try core.finishState(path, out);
                }
            }
        }

        pub fn stopInput(self: *Self) void {
            self.demand.withdraw(self.io);
        }

        pub fn Tasks(Down: type) type {
            var list: []const type = &.{};
            for (metas) |m| list = list ++ di.types(core.taskTypes(m, Join.Port(Self, Down)));
            return @Tuple(list);
        }

        // Each path has a demand of its own. The split is done with its
        // input when every path is.
        pub fn tasks(self: *Self, down: anytype, parent: *scope.Demand) Tasks(@TypeOf(down)) {
            self.demand = parent;
            self.fork.init(parent);
            const out = Join.connect(self, down);
            var all: Tasks(@TypeOf(down)) = undefined;
            comptime var at = 0;
            inline for (metas, &self.paths, &self.fork.paths) |m, *path, *need| {
                inline for (core.tasksOf(m, path, out, need)) |task| {
                    all[at] = task;
                    at += 1;
                }
            }
            return all;
        }
    };
    return .{ .name = name, .Output = output, .State = State, .spawns = spawns };
}
