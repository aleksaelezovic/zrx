//! Per-item operators: each one is a small state plus a `push`.
const metadata = @import("../inspection/metadata.zig");
const std = @import("std");
const di = @import("../di.zig");
const sources = @import("../sources.zig");
const core = @import("../pipe.zig");
const Flow = core.Flow;
const End = core.End;
const lift = core.lift;

/// Replaces each item with `handler(deps..., item)`.
pub fn map(comptime handler: anytype) Apply(.map, handler) {
    return .{};
}

/// Runs a handler for its effect and passes the original item on.
pub fn tap(comptime handler: anytype) Apply(.tap, handler) {
    return .{};
}

/// Keeps the items for which the predicate holds.
pub fn filter(comptime predicate: anytype) Apply(.filter, predicate) {
    return .{};
}

/// Stops at the first item for which the predicate is false.
pub fn takeWhile(comptime predicate: anytype) Apply(.takeWhile, predicate) {
    return .{};
}

/// All single-handler stages bind once and make one call per item. The
/// operation decides what to do with the answer. Only takeWhile needs state.
pub fn Apply(comptime kind: enum { map, tap, filter, takeWhile, forEach, drain }, comptime handler: anytype) type {
    return struct {
        const Op = @This();
        pub const zrx_operator = @tagName(kind);
        pub const zrx_inspection = metadata.declare(Op, .{
            .emission = switch (kind) {
                .filter, .takeWhile => .filtered,
                .map => .mapped,
                .tap => .unchanged,
                .drain, .forEach => .terminal,
            },
            .stage = inspectedStage,
            .declared_handler = handler,
            .validator = @as(?type, if (kind == .map) metadata.annotation(handler) else null),
        });
        pub const zrx_meta = if (kind == .drain) .{} else .{ .zrx = .{ .handler = if (kind == .map) metadata.lowered(handler) else handler } };

        pub const Stage = metadata.Standalone(@This()).Stage;

        fn inspectedStage(comptime Env: type, comptime In: type) type {
            const run = if (kind == .map) metadata.lowered(handler) else handler;
            const Call = di.Bound(zrx_operator, run, Env, &.{In});
            const R = Call.Return;
            switch (kind) {
                .map => if (di.Payload(R) == void) @compileError("map: handler returns no value; use tap(...) for an effect that keeps the item, or forEach(...) to end the pipe"),
                .filter, .takeWhile => expectHolds(zrx_operator, R, route_instead),
                .tap, .forEach, .drain => expectReturn(zrx_operator, "handler", R, void),
            }
            return struct {
                pub const Output = switch (kind) {
                    .map => di.Payload(R),
                    .forEach, .drain => End,
                    else => In,
                };

                call: Call,
                stopped: if (kind == .takeWhile) bool else void,

                pub fn init(self: *@This(), _: *const Op, env: Env) void {
                    self.* = .{ .call = .init(env), .stopped = if (kind == .takeWhile) false else {} };
                }

                pub fn push(self: *@This(), item: In, down: anytype) !Flow {
                    if (kind == .takeWhile and self.stopped) return .done;
                    const answer = try lift(self.call.call(.{item}));
                    switch (kind) {
                        .map => return down.push(answer),
                        .tap => return down.push(item),
                        .forEach, .drain => return .more,
                        .filter => {
                            if (!answer) return .more;
                            return down.push(item);
                        },
                        .takeWhile => {
                            if (answer) return down.push(item);
                            self.stopped = true;
                            return .done;
                        },
                    }
                }
            };
        }
    };
}

/// Running accumulation: emits `state = reducer(deps..., state, item)` after every item.
pub fn scan(seed: anytype, comptime reducer: anytype) Accumulate(.scan, Initial(State("scan/fold", reducer, @TypeOf(seed)) orelse seed), reducer) {
    return .{ .seed = .init(seed) };
}

/// Final accumulation: emits the last state once, when the stream ends
/// (the seed itself if there were no items).
pub fn fold(seed: anytype, comptime reducer: anytype) Accumulate(.fold, Initial(State("scan/fold", reducer, @TypeOf(seed)) orelse seed), reducer) {
    return .{ .seed = .init(seed) };
}

/// The type a reducer accumulates in, where that can be told without the
/// items: the state parameter the reducer declares, else the type of the
/// seed. A number written without a type (`0`) has none to give, so with
/// such a seed the reducer has to say: a composite one may declare
/// `State(Item) type`, what it accumulates items of type `Item` in, and
/// this is null until the items are known (`Inferred`). A seed that has a
/// type is never overruled by that declaration: `@as(u64, 0)` is how a
/// wider accumulator is chosen.
pub fn State(comptime who: []const u8, comptime reducer: anytype, comptime Seed: type) ?type {
    if (!di.isHandler(reducer)) @compileError(who ++ ": expected a reducer `fn (deps..., state, item) state`, got `" ++ @typeName(@TypeOf(reducer)) ++ "`");
    if (di.signature(who, reducer, 2).data[0]) |Declared| return Declared;
    switch (@typeInfo(Seed)) {
        .comptime_int, .comptime_float => {},
        else => return Seed,
    }
    if (@TypeOf(reducer) == type and @hasDecl(reducer, "State")) return null;
    @compileError(who ++ ": the seed is a `" ++ @typeName(Seed) ++ "`, a number without a type, and the reducer does not say what it accumulates in; write `@as(T, seed)`");
}

/// What `reducer` accumulates items of type `Item` in, for a `seed` that
/// `State` found no type for. The seed has to be a value of it.
fn Inferred(comptime who: []const u8, comptime reducer: anytype, comptime seed: anytype, comptime Item: type) type {
    const A = reducer.State(Item);
    const whole = @TypeOf(seed) == comptime_int;
    const fits = switch (@typeInfo(A)) {
        .float => if (whole) holdsWhole(A, seed) else keeps(A, seed),
        .int => (whole or @trunc(seed) == seed) and seed >= std.math.minInt(A) and seed <= std.math.maxInt(A),
        else => false,
    };
    if (!fits) @compileError(std.fmt.comptimePrint(
        "{s}: the seed `{s}` is not a `{s}`, which is what the reducer accumulates `{s}` items in; give a seed of that type, or choose another with `@as(T, seed)`",
        .{
            who,
            if (whole or @typeInfo(A) != .float) std.fmt.comptimePrint("{d}", .{seed}) else std.fmt.comptimePrint("{e}", .{seed}),
            @typeName(A),
            @typeName(Item),
        },
    ));
    return A;
}

/// Whether the float type `A` holds the whole number `seed` exactly, which
/// is what Zig asks of an integer literal that becomes a float.
fn holdsWhole(comptime A: type, comptime seed: comptime_int) bool {
    const nearest: A = @floatFromInt(seed);
    return std.math.isFinite(nearest) and @as(comptime_int, @intFromFloat(nearest)) == seed;
}

/// Whether `seed` is still the number that was written once it is an `A`.
/// It is rounded as Zig rounds a literal, and that is asked of the `A`: a
/// seed is not 0 because it was not written as 0, and `1e300` is infinite
/// as an `f32`.
fn keeps(comptime A: type, comptime seed: comptime_float) bool {
    const state: A = seed;
    return std.math.isFinite(state) and (state == 0) == (seed == 0);
}

/// A typed seed lives in the operator. A numeric literal lives in its
/// type until the reducer sees the item type. Neither needs a runtime tag.
pub fn Initial(comptime spec: anytype) type {
    const typed = @TypeOf(spec) == type;
    return struct {
        const Declared: ?type = if (typed) spec else null;
        value: if (typed) spec else void,

        pub fn init(seed: anytype) @This() {
            return .{ .value = if (typed) seed else {} };
        }

        /// All reductions feed the result back as the next state.
        pub fn Bind(comptime who: []const u8, comptime reducer: anytype, comptime Env: type, comptime Item: type) type {
            const A = if (typed) spec else Inferred(who, reducer, spec, Item);
            const Step = di.Bound(who, reducer, Env, &.{ A, Item });
            expectReturn(who, "reducer", Step.Return, A);
            return Step;
        }

        pub fn get(self: @This(), comptime T: type) T {
            return if (typed) self.value else spec;
        }
    };
}

fn Accumulate(comptime kind: enum { scan, fold }, comptime Seed: type, comptime reducer: anytype) type {
    return struct {
        pub const zrx_meta = .{ .zrx = .{ .handler = reducer } };
        pub const zrx_inspection = metadata.declare(@This(), .{ .result = Seed.Declared });

        seed: Seed,

        const Op = @This();
        pub const zrx_operator = @tagName(kind);

        pub fn Stage(comptime Env: type, comptime In: type) type {
            const Call = Seed.Bind(zrx_operator, reducer, Env, In);
            const A = di.Payload(Call.Return);
            return struct {
                pub const Output = A;

                call: Call,
                state: A,

                pub fn init(self: *@This(), op: *const Op, env: Env) void {
                    self.* = .{ .call = .init(env), .state = op.seed.get(A) };
                }

                pub fn push(self: *@This(), item: In, down: anytype) !Flow {
                    self.state = try lift(self.call.call(.{ self.state, item }));
                    return if (kind == .scan) down.push(self.state) else .more;
                }

                pub fn finish(self: *@This(), down: anytype) !void {
                    if (kind == .fold) _ = try down.push(self.state);
                }
            };
        }
    };
}

/// Passes the first `count` items, then tells upstream to stop.
pub fn take(count: usize) Prefix(.take) {
    return .{ .count = count };
}

/// Drops the first `count` items.
pub fn skip(count: usize) Prefix(.skip) {
    return .{ .count = count };
}

fn Prefix(comptime kind: enum { take, skip }) type {
    return struct {
        count: usize,
        pub const zrx_inspection = metadata.forwarding(@This());

        const Op = @This();
        pub const zrx_operator = @tagName(kind);

        pub fn Stage(comptime Env: type, comptime In: type) type {
            return struct {
                pub const Output = In;

                remaining: usize,

                pub const zrx_narrow = sources.FromSlice(In);

                pub fn narrow(self: *const @This(), source: *const zrx_narrow) zrx_narrow {
                    const items = source.items;
                    const cut = @min(self.remaining, items.len);
                    return .{ .items = if (kind == .take) items[0..cut] else items[cut..] };
                }

                pub fn init(self: *@This(), op: *const Op, _: Env) void {
                    self.remaining = op.count;
                }

                pub fn push(self: *@This(), item: In, down: anytype) !Flow {
                    if (self.remaining == 0) {
                        if (kind == .take) return .done;
                        return down.push(item);
                    }
                    self.remaining -= 1;
                    if (kind == .skip) return .more;
                    if (try down.push(item) == .done) return .done;
                    return if (self.remaining == 0) .done else .more;
                }
            };
        }
    };
}

/// Emits the elements of each array, slice, or batch item, in order.
pub fn flatten() Flatten {
    return .{};
}

const Flatten = struct {
    pub const zrx_operator = "flatten";
    pub const zrx_inspection = metadata.declare(@This(), .{ .emission = .elements });

    pub fn Stage(comptime _: type, comptime In: type) type {
        return struct {
            pub const Output = Element(In) orelse @compileError("flatten: items must be arrays, slices, or batches, got `" ++ @typeName(In) ++ "`");

            pub fn push(_: *@This(), item: In, down: anytype) !Flow {
                for (if (comptime isBatch(In)) item.slice() else item) |element| {
                    if (try down.push(element) == .done) return .done;
                }
                return .more;
            }
        };
    }
};

/// Up to `capacity` items stored inline. Only the first `len` are valid.
pub fn Batch(comptime T: type, comptime capacity: usize) type {
    return struct {
        pub const Item = T;
        pub const Capacity = capacity;

        items: [capacity]T,
        len: usize,

        pub fn slice(self: *const @This()) []const T {
            return self.items[0..self.len];
        }
    };
}

/// The element type of an array, a slice or a batch; null for anything else.
pub fn Element(comptime In: type) ?type {
    return switch (@typeInfo(In)) {
        .array => |array| array.child,
        .pointer => |pointer| switch (pointer.size) {
            .slice => pointer.child,
            .one => switch (@typeInfo(pointer.child)) {
                .array => |array| array.child,
                else => null,
            },
            else => null,
        },
        .@"struct" => if (isBatch(In)) In.Item else null,
        else => null,
    };
}

pub fn isBatch(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "Item") and @hasDecl(T, "Capacity") and
        @TypeOf(T.Item) == type and @TypeOf(T.Capacity) == usize and T == Batch(T.Item, T.Capacity);
}

/// Groups items into inline batches of `size` (the last may be shorter).
pub fn batch(comptime size: usize) Batching(size) {
    if (size == 0) @compileError("batch: size must be at least 1");
    return .{};
}

fn Batching(comptime size: usize) type {
    return struct {
        pub const zrx_operator = "batch";
        pub const zrx_inspection = metadata.declare(@This(), .{ .emission = .grouped });

        pub fn Stage(comptime Env: type, comptime In: type) type {
            return struct {
                pub const Output = Batch(In, size);
                pub const Storage = [size]In;

                items: *Storage,
                len: usize = 0,

                pub fn init(self: *@This(), _: *const Batching(size), _: Env, items: *Storage) void {
                    self.* = .{ .items = items };
                }

                pub fn push(self: *@This(), item: In, down: anytype) !Flow {
                    self.items[self.len] = item;
                    self.len += 1;
                    if (self.len < size) return .more;
                    self.len = 0;
                    return down.push(.{ .items = self.items.*, .len = size });
                }

                pub fn finish(self: *@This(), down: anytype) !void {
                    if (self.len == 0) return;
                    const pending = self.len;
                    self.len = 0;
                    _ = try down.push(.{ .items = self.items.*, .len = pending });
                }
            };
        }
    };
}

/// What a predicate finds, read in one place. A predicate answers `bool`,
/// or an optional when it finds a value in the item, as the condition of an
/// `if` does: this is `T` for `?T` (or `E!?T`) and null for `bool`. Anything
/// else is not a predicate.
pub fn Finds(comptime who: []const u8, comptime R: type) ?type {
    return switch (@typeInfo(di.Payload(R))) {
        .bool => null,
        .optional => |found| found.child,
        else => @compileError(who ++ ": predicate must return `bool`, or an optional when it finds a value, got `" ++ @typeName(R) ++ "`"),
    };
}

/// Requires a predicate that answers `bool`, where there is nowhere for a
/// value to go. One that finds a value is told so, with `instead`.
pub fn expectHolds(comptime who: []const u8, comptime R: type, comptime instead: []const u8) void {
    if (@typeInfo(di.Payload(R)) == .optional) @compileError(
        who ++ ": predicate finds a value (`" ++ @typeName(R) ++ "`), which " ++ who ++ " cannot pass on; " ++ instead,
    );
    expectReturn(who, "predicate", R, bool);
}

/// What to write where an operator only keeps or drops an item.
const route_instead = "write `route(.{ when(predicate, .{ ... }) })` to go on with what it found, or return `bool`";

/// Requires `R` to be `Want` or `E!Want`.
fn expectReturn(comptime who: []const u8, comptime what: []const u8, comptime R: type, comptime Want: type) void {
    if (di.Payload(R) != Want) @compileError(
        who ++ ": " ++ what ++ " must return `" ++ @typeName(Want) ++ "` or `E!" ++ @typeName(Want) ++ "`, got `" ++ @typeName(R) ++ "`",
    );
}
