//! const total = z.pipe(.{ z.filter(even), z.fold(0, add), z.forEach(store) })
//!     .withMetadata("purpose", "sum even numbers");
//! try total.run(z.fromSlice(items), .{&result});
//!
//! A pipe ending in a sink runs with a source and dependencies keyed by type.
//! Each occurrence gets fresh state. Use `p.metadata.get("purpose")` at compile
//! time. A missing key yields null.
//!
//! Branch sends each item to every live path. Route takes the first match.
//! Paths that emit values share one downstream input. Queue and concurrent
//! buffer items by value, so borrowed data must stay valid until consumed.
const std = @import("std");
const di = @import("di.zig");
const core = @import("pipe.zig");
const Pipe = core.Pipe;
const sources = @import("source.zig");

pub const pipe = Pipe.pipe;
pub const step = Pipe.step;
pub const branch = Pipe.branch;
pub const route = Pipe.route;
pub const queue = Pipe.queue;
pub const concurrent = Pipe.concurrent;
pub const when = core.when;
pub const otherwise = core.otherwise;
pub const fromSlice = sources.fromSlice;
pub const fromProducer = sources.fromProducer;
pub const merge = sources.merge;
pub const Stop = core.Stop;
pub const Flow = core.Flow;
pub const End = core.End;
pub const Bound = di.Bound;

const Action = enum { map, tap, filter, takeWhile, forEach, drain };

pub fn map(comptime f: anytype) Pipe {
    return unary(.map, f);
}
pub fn tap(comptime f: anytype) Pipe {
    return unary(.tap, f);
}
pub fn filter(comptime f: anytype) Pipe {
    return unary(.filter, f);
}
pub fn takeWhile(comptime f: anytype) Pipe {
    return unary(.takeWhile, f);
}
pub fn forEach(comptime f: anytype) Pipe {
    return unary(.forEach, f);
}
pub fn drain() Pipe {
    return unary(.drain, discard);
}
fn discard(_: anytype) void {}

fn unary(comptime action: Action, comptime f: anytype) Pipe {
    return Pipe.define(@tagName(action), @TypeOf(.{}), each, .{ .action = action, .handler = f });
}

fn each(In: type, _: type, comptime spec: anytype) type {
    const action: Action = spec.action;
    const name = @tagName(action);
    const Call = di.Bound(spec.handler, &.{In});
    const found = ", found one that returns " ++ @typeName(Call.Output);
    switch (action) {
        .map => if (Call.Output == void) @compileError("map expects a handler that returns a value: use tap or forEach for an effect"),
        .filter, .takeWhile => if (Call.Output != bool) @compileError(name ++ " expects a predicate that returns bool" ++ found),
        .tap, .forEach, .drain => if (Call.Output != void) @compileError(name ++ " expects a handler that returns nothing" ++ found ++ ": use map to emit it"),
    }
    const stops = action == .takeWhile;
    return struct {
        pub const Output = switch (action) {
            .map => Call.Output,
            .forEach, .drain => End,
            .tap, .filter, .takeWhile => In,
        };
        call: Call,
        stopped: if (stops) bool else void = if (stops) false else {},

        pub fn init(self: *@This(), env: anytype) void {
            self.* = .{ .call = .init(env) };
        }

        pub fn push(self: *@This(), item: In, down: anytype) !Flow {
            if (stops and self.stopped) return .done;
            const result = try self.call.call(.{item});
            switch (action) {
                .map => return down.push(result),
                .tap => return down.push(item),
                .forEach, .drain => return .more,
                .filter => {
                    if (result) return down.push(item);
                    return .more;
                },
                .takeWhile => {
                    if (result) return down.push(item);
                    self.stopped = true;
                    return .done;
                },
            }
        }
    };
}

pub fn take(n: anytype) Pipe.define("take", @TypeOf(.{n}), prefix, .take).Value() {
    return Pipe.define("take", @TypeOf(.{n}), prefix, .take).init(.{n});
}
pub fn skip(n: anytype) Pipe.define("skip", @TypeOf(.{n}), prefix, .skip).Value() {
    return Pipe.define("skip", @TypeOf(.{n}), prefix, .skip).init(.{n});
}

fn prefix(In: type, _: type, comptime mode: enum { take, skip }) type {
    return struct {
        pub const Output = In;
        left: usize,

        pub fn init(self: *@This(), n: usize, _: anytype) void {
            self.left = n;
        }

        pub fn push(self: *@This(), item: In, down: anytype) !Flow {
            if (self.left == 0) {
                if (mode == .take) return .done;
                return down.push(item);
            }
            self.left -= 1;
            if (mode == .skip) return .more;
            if (try down.push(item) == .done) return .done;
            return if (self.left == 0) .done else .more;
        }
    };
}

pub fn scan(seed: anytype, comptime f: anytype) Pipe.define("scan", @TypeOf(.{seed}), reduce, .{ Reducing.scan, f }).Value() {
    return Pipe.define("scan", @TypeOf(.{seed}), reduce, .{ Reducing.scan, f }).init(.{seed});
}
pub fn fold(seed: anytype, comptime f: anytype) Pipe.define("fold", @TypeOf(.{seed}), reduce, .{ Reducing.fold, f }).Value() {
    return Pipe.define("fold", @TypeOf(.{seed}), reduce, .{ Reducing.fold, f }).init(.{seed});
}

const Reducing = enum { scan, fold };

// The state has the type its reducer declares, else the type of the seed.
fn reduce(In: type, Args: type, comptime spec: anytype) type {
    const mode, const f = spec;
    const Seed = di.types(Args)[0];
    const name = @tagName(mode);
    if (@typeInfo(@TypeOf(f)) != .@"fn") @compileError(name ++ " expects a reducer function, found " ++ @typeName(@TypeOf(f)));
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len < 2) @compileError(name ++ " expects a reducer that takes the state and an item");
    const A = params[params.len - 2] orelse Seed;
    if (A == comptime_int or A == comptime_float)
        @compileError(name ++ " cannot tell the type of its state: write the seed as @as(T, seed)");
    const Call = di.Bound(f, &.{ A, In });
    if (Call.Output != A)
        @compileError(name ++ " expects a reducer that returns its state, a " ++ @typeName(A) ++ ", found one that returns " ++ @typeName(Call.Output));
    return struct {
        pub const Output = A;
        call: Call,
        state: A,

        pub fn init(self: *@This(), seed: A, env: anytype) void {
            self.* = .{ .state = seed, .call = .init(env) };
        }

        pub fn push(self: *@This(), item: In, down: anytype) !Flow {
            self.state = try self.call.call(.{ self.state, item });
            if (mode == .scan) return down.push(self.state);
            return .more;
        }

        // A fold owes its result when the input ends, also to a
        // receiver that is done and will refuse it.
        pub fn finish(self: *@This(), down: anytype) !void {
            if (mode == .fold) _ = try down.push(self.state);
            return down.finish();
        }
    };
}

pub fn flatten() Pipe {
    return Pipe.define("flatten", @TypeOf(.{}), flat, {});
}

fn flat(In: type, _: type, _: void) type {
    const iterable = switch (@typeInfo(In)) {
        .pointer => |pointer| pointer.size == .slice or (pointer.size == .one and @typeInfo(pointer.child) == .array),
        .array => true,
        else => false,
    };
    if (!iterable) @compileError("flatten expects slices or arrays, found " ++ @typeName(In));
    return struct {
        pub const Output = std.meta.Elem(In);
        pub fn push(_: *@This(), items: In, down: anytype) !Flow {
            for (items) |item| if (try down.push(item) == .done) return .done;
            return .more;
        }
    };
}
