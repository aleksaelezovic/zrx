//! The operators that run where they are pushed to. Each is a pipe whose
//! state has `push`, and `finish` where it still owes something at the end.
const std = @import("std");
const di = @import("di.zig");
const core = @import("pipe.zig");
const Flow = core.Flow;
const End = core.End;
const Meta = core.Meta;
const Pipe = core.Pipe;

const Action = enum { map, tap, filter, takeWhile, forEach, drain };

pub fn map(comptime f: anytype) Each(.map, f) {
    return .{ .settings = {} };
}
pub fn tap(comptime f: anytype) Each(.tap, f) {
    return .{ .settings = {} };
}
pub fn filter(comptime f: anytype) Each(.filter, f) {
    return .{ .settings = {} };
}
pub fn takeWhile(comptime f: anytype) Each(.takeWhile, f) {
    return .{ .settings = {} };
}
pub fn forEach(comptime f: anytype) Each(.forEach, f) {
    return .{ .settings = {} };
}
pub fn drain() Each(.drain, discard) {
    return .{ .settings = {} };
}
fn discard(_: anytype) void {}

fn Each(comptime action: Action, comptime f: anytype) type {
    return Pipe(void, each, .{ .action = action, .handler = f });
}

fn each(In: type, _: type, comptime spec: anytype) Meta {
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
    return .{
        .name = name,
        .Output = switch (action) {
            .map => Call.Output,
            .forEach, .drain => End,
            .tap, .filter, .takeWhile => In,
        },
        .State = struct {
            call: Call,
            stopped: if (stops) bool else void = if (stops) false else {},

            pub fn init(self: *@This(), _: void, env: anytype) void {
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
        },
    };
}

pub fn take(n: usize) Pipe(usize, prefix, .take) {
    return .{ .settings = n };
}
pub fn skip(n: usize) Pipe(usize, prefix, .skip) {
    return .{ .settings = n };
}

fn prefix(In: type, _: type, comptime mode: enum { take, skip }) Meta {
    return .{ .name = @tagName(mode), .Output = In, .State = struct {
        left: usize,

        pub fn init(self: *@This(), count: usize, _: anytype) void {
            self.left = count;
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
    } };
}

pub fn scan(seed: anytype, comptime f: anytype) Reduce(.scan, @TypeOf(seed), f) {
    return .{ .settings = seed };
}
pub fn fold(seed: anytype, comptime f: anytype) Reduce(.fold, @TypeOf(seed), f) {
    return .{ .settings = seed };
}

const Reducing = enum { scan, fold };

// The state has the type its reducer declares, else the type of the seed.
fn Reduce(comptime mode: Reducing, Seed: type, comptime f: anytype) type {
    const name = @tagName(mode);
    if (@typeInfo(@TypeOf(f)) != .@"fn") @compileError(name ++ " expects a reducer function, found " ++ @typeName(@TypeOf(f)));
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    if (params.len < 2) @compileError(name ++ " expects a reducer that takes the state and an item");
    const A = params[params.len - 2] orelse Seed;
    if (A == comptime_int or A == comptime_float)
        @compileError(name ++ " cannot tell the type of its state: write the seed as @as(T, seed)");
    return Pipe(A, reduce, .{ .mode = mode, .handler = f });
}

fn reduce(In: type, A: type, comptime spec: anytype) Meta {
    const mode: Reducing = spec.mode;
    const name = @tagName(mode);
    const Call = di.Bound(spec.handler, &.{ A, In });
    if (Call.Output != A)
        @compileError(name ++ " expects a reducer that returns its state, a " ++ @typeName(A) ++ ", found one that returns " ++ @typeName(Call.Output));
    return .{
        .name = name,
        .Output = A,
        .State = struct {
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
        },
    };
}

pub fn flatten() Pipe(void, flat, {}) {
    return .{ .settings = {} };
}

fn flat(In: type, _: type, _: void) Meta {
    const iterable = switch (@typeInfo(In)) {
        .pointer => |pointer| pointer.size == .slice or (pointer.size == .one and @typeInfo(pointer.child) == .array),
        .array => true,
        else => false,
    };
    if (!iterable) @compileError("flatten expects slices or arrays, found " ++ @typeName(In));
    return .{ .name = "flatten", .Output = std.meta.Elem(In), .State = struct {
        pub fn push(_: *@This(), items: In, down: anytype) !Flow {
            for (items) |item| if (try down.push(item) == .done) return .done;
            return .more;
        }
    } };
}
