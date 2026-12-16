//! `each` and `using` construct a fresh pipe per item. `attempt` and
//! `recover` keep their error paths for the stream. All four run their
//! sub-pipes synchronously.
const metadata = @import("../inspection/metadata.zig");
const std = @import("std");
const di = @import("../di.zig");
const core = @import("../pipe.zig");
const program = @import("../program.zig");
const resources = @import("../resources.zig");
const sources = @import("../sources.zig");
const failure = @import("../failure.zig");
const Failed = failure.Failed;
const Flow = core.Flow;
const End = core.End;
const Closed = core.Closed;
const lift = core.lift;

// ---------------------------------------------------------------------------
// each and using
// ---------------------------------------------------------------------------

/// A nested program per item. `source_of(deps..., item)` returns a source; a
/// fresh `sub` is constructed, the source runs into it to its end, and `sub`
/// is finished, all before the push of that item returns. State in `sub`
/// lasts one item: a `fold` there emits once per item.
///
/// What `sub` emits goes on as `Tagged(Item, Emitted)`: `.item` is the value
/// and `.source` the item it came from, of the type `source_of` declares for
/// it (the item's own type when that parameter is `anytype`).
pub fn each(comptime source_of: anytype, sub: anytype) PerItem(.each, source_of, core.NormalizedPipe("each", @TypeOf(sub))) {
    return .{ .pipe = core.normalizePipe("each", sub) };
}

/// Bind values and resources for one push. The handler makes a tuple of
/// bindings from the item. Only the fresh sub-pipe sees them.
pub fn using(comptime bindings_of: anytype, sub: anytype) PerItem(.using, bindings_of, core.NormalizedPipe("using", @TypeOf(sub))) {
    return .{ .pipe = core.normalizePipe("using", sub) };
}

/// A fresh pipe per item. `each` changes its source, `using` changes its
/// environment. In either case only a stop from outside ends the stream.
fn PerItem(comptime kind: enum { each, using }, comptime make: anytype, comptime Sub: type) type {
    return struct {
        pub const zrx_meta = .{ .zrx = .{ .subpipes = .{ .get = children, .replace = replace } } };

        fn children(op: Op) struct { Sub } {
            return .{op.pipe};
        }

        fn replace(_: Op, parts: anytype) PerItem(kind, make, @TypeOf(parts[0])) {
            return .{ .pipe = parts[0] };
        }

        pub const zrx_inspection = metadata.declare(@This(), .{ .emission = .nested, .stage = inspectedStage, .paths = paths });

        fn paths(g: anytype, start: usize, continues: bool) usize {
            if (kind == .using) return g.pipe(Sub, start, continues);
            const S = if (@typeInfo(@TypeOf(make)) == .@"fn") @typeInfo(@TypeOf(make)).@"fn".return_type else null;
            const item = if (S) |T| (if (program.isSource(di.Payload(T))) di.Payload(T).Item else null) else null;
            const source = g.add(.{ .kind = .source, .name = "source per item", .item = item, .parents = &.{start} });
            const end = g.pipe(Sub, source, true);
            return g.add(.{ .kind = .path, .name = "tag with outer item", .parents = &.{end} });
        }

        pipe: Sub,

        const Op = @This();
        pub const zrx_operator = @tagName(kind);

        pub const Stage = metadata.Standalone(@This()).Stage;

        fn inspectedStage(comptime Env: type, comptime In: type) type {
            @setEvalBranchQuota(di.quota);
            const R = di.Bound(zrx_operator, make, Env, &.{In}).Return;
            const Made = di.Payload(R);
            if (kind == .each and !program.isSource(Made))
                @compileError("each: `source_of` must return a source such as fileBytes(...), got `" ++ @typeName(R) ++ "`");
            const Local = if (kind == .using) resources.Inner(Env, Made) else Env;
            const Item = if (kind == .each) Made.Item else In;
            const Chain = metadata.stage(Sub, Local, Item);
            const T = Chain.Output;
            if (kind == .each and T == End)
                @compileError("each: the sub-pipe ends with a terminal operator, so it emits nothing to pair with the item; remove it and end the pipe after each(...)");
            if (Chain.has_boundary)
                @compileError(zrx_operator ++ ": the sub-pipe contains a task boundary, but it lives for one item; keep it synchronous and put task boundaries outside " ++ zrx_operator ++ "(...)");

            return struct {
                pub const zrx_meta = .{ .zrx = .{ .chains = &[_]type{Chain} } };
                pub const Output = if (kind == .each) sources.Tagged(di.signature(zrx_operator, make, 1).data[0] orelse In, T) else T;

                op: *const Op,
                env: Env,

                pub fn init(self: *@This(), op: *const Op, env: Env) void {
                    self.* = .{ .op = op, .env = env };
                }

                pub fn push(self: *@This(), item: In, down: anytype) !Flow {
                    const made = try lift(di.invoke(make, self.env, .{item}));
                    var done = false;
                    const body: Body(@TypeOf(down)) = .{ .pipe = &self.op.pipe, .item = item, .down = down, .done = &done };
                    if (kind == .using) {
                        try resources.run(made, self.env, .rescued, body);
                    } else {
                        try body.run(self.env, made);
                    }
                    return if (done) .done else .more;
                }

                fn Body(comptime Down: type) type {
                    return struct {
                        pipe: *const Sub,
                        item: In,
                        down: Down,
                        done: *bool,

                        const Self = @This();

                        pub fn call(self: Self, env: Local, comptime _: bool) !void {
                            return self.run(env, sources.fromValue(self.item));
                        }

                        fn run(self: Self, env: Local, source: anytype) !void {
                            return Chain.drive(self.pipe, env, &source, if (T == End) Closed{} else self);
                        }

                        pub fn push(self: Self, value: T) !Flow {
                            const output: Output = if (kind == .each) .{ .source = self.item, .item = value } else value;
                            if (try self.down.push(output) == .done) {
                                self.done.* = true;
                                return .done;
                            }
                            return .more;
                        }
                    };
                }
            };
        }
    };
}

// ---------------------------------------------------------------------------
// error paths: attempt and recover
// ---------------------------------------------------------------------------

/// The error set an error path is for, checked where the operator is written.
fn Handled(comptime who: []const u8, comptime example: []const u8, comptime handler: []const u8, comptime handled: anytype) type {
    if (@TypeOf(handled) != type or @typeInfo(handled) != .error_set) @compileError(
        who ++ ": the errors to take must be an error set such as `ParseError`, or `anyerror`, got `" ++
            (if (@TypeOf(handled) == type) @typeName(handled) else @typeName(@TypeOf(handled))) ++
            "`; write `" ++ example ++ "`, where `" ++ handler ++ "` takes a `Failed(ParseError, Item)`",
    );
    // Said where the set is written: what the guarded operators can fail
    // with is not always known, but a set that takes nothing takes nothing.
    if (!failure.takesAny(handled, .passes, anyerror)) @compileError(
        who ++ ": `" ++ @typeName(handled) ++ "` holds no error an error path takes, so its path would never be taken. `error.Canceled` always passes, " ++
            "whatever the set says; name the errors to take, such as `ParseError`, or `anyerror`",
    );
    return handled;
}

/// What stands between a sub-pipe that rejoins and the pipe after it: the
/// `down` the sub-pipe is given. A failure of the pipe after it does not
/// travel back through the sub-pipe, where it would look like the
/// sub-pipe's own and a `recover` in there could take it. It is set aside,
/// the sub-pipe is told that nothing more is wanted, and whoever pushed
/// returns it once the sub-pipe has returned.
///
/// Everything a sub-pipe of `attempt` hands to the pipe after it goes
/// through one of these: what either sub-pipe emits for an item, and what
/// either emits at the end of the stream.
fn Seal(comptime Down: type, comptime T: type) type {
    return struct {
        down: Down,
        failed: ?Outside = null,

        const Sealed = @This();

        /// What a push into `Down` can fail with.
        const Outside = @typeInfo(@TypeOf(@as(Down, undefined).push(@as(T, undefined)))).error_union.error_set;

        pub fn push(self: *Sealed, value: T) error{}!Flow {
            if (self.failed != null) return .done;
            return self.down.push(value) catch |err| {
                self.failed = err;
                return .done;
            };
        }

        /// A downstream failure takes priority even if the sub-pipe
        /// failed after receiving .done. Only the latter can be handled.
        fn check(self: *Sealed, result: anytype) !di.Payload(@TypeOf(result)) {
            if (self.failed) |err| return err;
            return result;
        }
    };
}

/// `sub`, with a failure turned into a value. When `sub` fails for an item
/// with an error in `handled`, a `Failed(handled, Item)` goes down `path`,
/// with the item as it was at the `attempt`, and what `path` emits takes the
/// place of what `sub` would have. Where `recover` takes a failed item out
/// of the pipe, this keeps it, as whatever the path makes of the failure.
///
/// `handled` selects what the path takes, as it does for `recover`: an error
/// set, or `anyerror`. Every other error of `sub` fails the run, and
/// `error.Canceled` is never taken. The path has stages and state of its own
/// for the whole stream, and is finished after `sub`.
///
/// What `sub` had already emitted for the item is not taken back, and its
/// stages keep the state the item gave them. A failure of the pipe *after*
/// the `attempt` is neither sub-pipe's: it fails the run as it would without
/// the `attempt`, whichever of the two was emitting, for an item or at the
/// end of the stream, and a `recover` inside either does not see it.
pub fn attempt(sub: anytype, comptime handled: anytype, path: anytype) Attempt(
    core.NormalizedPipe("attempt", @TypeOf(sub)),
    Handled("attempt", "attempt(sub, ParseError, .{ map(fallback) })", "fallback", handled),
    ErrorPath(@TypeOf(path)),
) {
    return .{ .pipe = core.normalizePipe("attempt", sub), .path = core.normalizePipe("attempt", path) };
}

/// The type of an `attempt`'s error path. A handler is what stood here before
/// the path did.
fn ErrorPath(comptime Given: type) type {
    if (Given == type or @typeInfo(Given) == .@"fn") @compileError(
        "attempt: the last argument is the error path, a pipe from the failure to what the sub-pipe emits, not a handler; " ++
            "write `attempt(sub, ParseError, .{ map(fallback) })`, where `fallback` takes a `Failed(ParseError, Item)`",
    );
    return core.NormalizedPipe("attempt", Given);
}

fn Attempt(comptime Sub: type, comptime E: type, comptime Path: type) type {
    return struct {
        pub const zrx_meta = .{ .zrx = .{ .subpipes = .{ .get = children, .replace = replace } } };

        fn children(op: Op) struct { Sub, Path } {
            return .{ op.pipe, op.path };
        }

        fn replace(_: Op, parts: anytype) Attempt(@TypeOf(parts[0]), E, @TypeOf(parts[1])) {
            return .{ .pipe = parts[0], .path = parts[1] };
        }

        pub const zrx_inspection = metadata.declare(@This(), .{ .emission = .nested, .stage = inspectedStage, .paths = paths });

        fn paths(g: anytype, start: usize, _: bool) usize {
            const ok = g.pipe(Sub, start, true);
            const failed = g.add(.{ .kind = .handled_error, .name = "handled item error", .declaration = E, .parents = &.{start} });
            const fallback = g.pipe(Path, failed, true);
            return g.add(.{ .kind = .join, .name = "rejoin", .parents = &.{ ok, fallback } });
        }

        pipe: Sub,
        path: Path,

        const Op = @This();
        pub const zrx_operator = "attempt";

        /// A `down` that takes what `sub` emits and cannot fail.
        fn Taking(comptime T: type) type {
            return struct {
                pub fn push(_: @This(), _: T) error{}!Flow {
                    return .more;
                }
            };
        }

        /// The errors `sub` itself can fail an item with: those of a push
        /// into it when the pipe after it cannot fail.
        fn checkFailure(comptime Chain: type, comptime In: type) void {
            const Pushed = @TypeOf(@as(*Chain, undefined).push(@as(In, undefined), Taking(Chain.Output){}));
            const Own = @typeInfo(Pushed).error_union.error_set;
            if (@typeInfo(Own).error_set.error_names) |names| {
                if (names.len == 0) @compileError("attempt: the sub-pipe cannot fail; there is nothing to fall back from");
                if (!failure.takesAny(E, .passes, Own)) @compileError(
                    "attempt: the sub-pipe cannot fail with an error in `" ++ @typeName(E) ++ "`, so the error path would never be taken; it can fail with `" ++ errorNames(Own) ++ "`",
                );
            }
        }

        /// `Own` as one would write it: an inferred error set has no such name.
        fn errorNames(comptime Own: type) []const u8 {
            const names = @typeInfo(Own).error_set.error_names orelse return "anyerror";
            var text: []const u8 = "error{";
            for (names, 0..) |error_name, i| text = text ++ (if (i == 0) "" else ",") ++ error_name;
            return text ++ "}";
        }

        pub const Stage = metadata.Standalone(@This()).Stage;

        fn inspectedStage(comptime Env: type, comptime In: type) type {
            @setEvalBranchQuota(di.quota);
            const Chain = metadata.stage(Sub, Env, In);
            const T = Chain.Output;
            if (T == End) @compileError("attempt: the sub-pipe ends with a terminal operator, so it emits nothing an error path could take the place of; remove it and end the pipe after attempt(...)");
            if (Chain.has_boundary)
                @compileError("attempt: the sub-pipe contains a task boundary, and a failure beyond it is not the item's; put the boundary outside attempt(...)");
            checkFailure(Chain, In);
            const Fallback = metadata.stage(Path, Env, Failed(E, In));
            const R = Fallback.Output;
            if (R == End) @compileError(
                "attempt: the error path ends with a terminal operator, but the item is kept: the path must emit `" ++ @typeName(T) ++
                    "` like the sub-pipe; to take a failed item out of the pipe, use recover(...)",
            );
            if (R != T) @compileError(
                "attempt: the error path must emit `" ++ @typeName(T) ++ "` like the sub-pipe, got `" ++ @typeName(R) ++ "`",
            );
            if (Fallback.has_boundary)
                @compileError("attempt: the error path contains a task boundary, and a failure taken beyond it is no longer the item's; keep the path synchronous");
            return struct {
                pub const zrx_meta = .{ .zrx = .{ .chains = &[_]type{ Chain, Fallback } } };
                pub const Output = T;

                chain: Chain,
                fallback: Fallback,

                const Self = @This();

                pub fn init(self: *Self, op: *const Op, env: Env) void {
                    self.chain.init(&op.pipe, env);
                    self.fallback.init(&op.path, env);
                }

                pub fn push(self: *Self, item: In, down: anytype) !Flow {
                    var seal: Seal(@TypeOf(down), T) = .{ .down = down };
                    const result = self.chain.push(item, &seal);
                    if (seal.failed) |err| return err;
                    return result catch |err| switch (failure.take(E, .passes, err)) {
                        .left => |rest| return rest,
                        .taken => |taken| seal.check(self.fallback.push(.{ .err = taken, .item = item }, &seal)),
                    };
                }

                pub fn finish(self: *Self, down: anytype) !void {
                    var seal: Seal(@TypeOf(down), T) = .{ .down = down };
                    try seal.check(self.chain.finish(&seal));
                    return seal.check(self.fallback.finish(&seal));
                }
            };
        }
    };
}

/// Guards the operators after it: when one of them fails for an item with an
/// error in `handled`, the item leaves the pipe and `Failed(handled, Item)`
/// goes down `path` instead, a terminated pipe with stages, state and an end
/// of the stream of its own.
///
/// `handled` selects what is taken: an error set such as `ParseError` lets
/// every other error pass, `anyerror` takes everything. `error.Canceled` is
/// never handed to the path. What the path does with a failure decides how
/// it ends: taking it skips the item, answering `.done` (a `take` in the
/// path) ends the stream as it ends anywhere, and an error of the path's
/// own fails the run.
///
/// A value that a stage *before* the `recover` emits at the end of the stream
/// is an item like any other. Errors of a later stage's own `finish`, or
/// beyond a `queue`, are not per-item and fail the run.
pub fn recover(comptime handled: anytype, path: anytype) Recover(
    Handled("recover", "recover(ParseError, .{ forEach(report) })", "report", handled),
    core.NormalizedPipe("recover", @TypeOf(path)),
) {
    return .{ .path = core.normalizePipe("recover", path) };
}

fn Recover(comptime E: type, comptime P: type) type {
    return struct {
        pub const zrx_meta = .{ .zrx = .{ .subpipes = .{ .get = children, .replace = replace } } };

        fn children(op: Op) struct { P } {
            return .{op.path};
        }

        fn replace(_: Op, parts: anytype) Recover(E, @TypeOf(parts[0])) {
            return .{ .path = parts[0] };
        }

        pub const zrx_inspection = metadata.declare(@This(), .{ .emission = .unchanged, .stage = inspectedStage, .paths = paths });

        fn paths(g: anytype, start: usize, _: bool) usize {
            const failed = g.add(.{ .kind = .handled_error, .name = "handled downstream push error", .declaration = E, .parents = &.{start} });
            _ = g.pipe(P, failed, false);
            return start;
        }

        path: P,

        const Op = @This();
        pub const zrx_operator = "recover";

        pub const Stage = metadata.Standalone(@This()).Stage;

        fn inspectedStage(comptime Env: type, comptime In: type) type {
            @setEvalBranchQuota(di.quota);
            const Chain = metadata.stage(P, Env, Failed(E, In));
            const T = Chain.Output;
            if (T != End) @compileError(
                "recover: the error path still emits `" ++ @typeName(T) ++
                    "`, but a failed item has left the pipe; end the path with forEach(...), drain() or another terminal operator",
            );
            if (Chain.has_boundary)
                @compileError("recover: the error path contains a task boundary, and a failure taken beyond it is no longer the item's; keep the path synchronous");
            return struct {
                pub const zrx_meta = .{ .zrx = .{ .chains = &[_]type{Chain} } };
                pub const Output = In;

                chain: Chain,

                const Self = @This();

                pub fn init(self: *Self, op: *const Op, env: Env) void {
                    self.chain.init(&op.path, env);
                }

                pub fn push(self: *Self, item: In, down: anytype) !Flow {
                    return down.push(item) catch |err| switch (failure.take(E, .passes, err)) {
                        .left => |rest| return rest,
                        // The failure goes down the path. A path that wants
                        // no more ends the stream: nobody is left to take
                        // the next failure.
                        .taken => |taken| {
                            if (try self.chain.push(.{ .err = taken, .item = item }, Closed{}) == .done) return .done;
                            return .more;
                        },
                    };
                }

                pub fn finish(self: *Self, _: anytype) !void {
                    return self.chain.finish(Closed{});
                }
            };
        }
    };
}
