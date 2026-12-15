//! Flow operators: where a pipe crosses a task boundary or splits.
const metadata = @import("../inspection/metadata.zig");
const std = @import("std");
const Io = std.Io;
const di = @import("../di.zig");
const core = @import("../pipe.zig");
const completion = @import("../completion.zig");
const transform = @import("transform.zig");
const Flow = core.Flow;
const End = core.End;
const Closed = core.Closed;
const lift = core.lift;

// ---------------------------------------------------------------------------
// queue
// ---------------------------------------------------------------------------

/// A bounded task boundary. Pass a comptime capacity for stack storage, or
/// a pointer to a mutable fixed-size array to use its slots for the run.
/// Upstream waits when the buffer is full. Needs a `std.Io` dependency.
/// Inline so that a typed comptime capacity can shape the return type
/// while a buffer address can be supplied at runtime.
pub inline fn queue(storage: anytype) (switch (@typeInfo(@TypeOf(storage))) {
    .comptime_int, .int => Queue(queueCapacity(storage), void),
    .pointer => QueueFromBuffer(@TypeOf(storage)),
    else => @compileError("queue: expected a comptime capacity like `queue(32)` or a mutable array pointer like `queue(&slots)`"),
}) {
    return if (@typeInfo(@TypeOf(storage)) == .pointer) .{ .slots = storage } else .{ .slots = {} };
}

fn queueCapacity(comptime capacity: anytype) usize {
    if (capacity < 0 or capacity > std.math.maxInt(usize))
        @compileError("queue: capacity must fit in usize; pass a positive comptime capacity");
    return @intCast(capacity);
}

fn QueueFromBuffer(comptime Pointer: type) type {
    const ptr = @typeInfo(Pointer).pointer;
    if (ptr.size == .one and !ptr.attrs.@"const" and !ptr.attrs.@"volatile" and
        !ptr.attrs.@"allowzero" and @typeInfo(ptr.child) == .array)
    {
        if (std.meta.alignment(Pointer) < @alignOf(ptr.child))
            @compileError("queue: buffer is under-aligned; use a naturally aligned array of the item type");
        const array = @typeInfo(ptr.child).array;
        return Queue(array.len, *[array.len]array.child);
    }
    @compileError("queue: buffer must be a mutable fixed-size array pointer; pass `&slots` for `var slots: [N]T`");
}

fn Queue(comptime capacity: usize, comptime Buffer: type) type {
    if (capacity == 0) @compileError("queue: capacity must be at least 1");
    return struct {
        pub const zrx_meta = .{ .zrx = .{
            .boundary = true,
            .queue = .{
                .capacity = capacity,
                .storage = if (Buffer == void) .inline_buffer else .caller_owned,
            },
        } };

        pub const zrx_inspection = metadata.forwarding(@This());
        slots: Buffer,

        const Op = @This();
        pub const zrx_operator = "queue";

        pub fn Stage(comptime Env: type, comptime In: type) type {
            if (!di.has(Env, Io)) @compileError("queue: needs `std.Io` to run its consumer task; pass `io` to `run(.{ io, ... })`");
            if (@sizeOf(In) == 0) @compileError("queue: items of type `" ++ @typeName(In) ++ "` carry no data to buffer");
            if (Buffer != void) {
                const Slot = std.meta.Child(std.meta.Child(Buffer));
                if (Slot != In) @compileError(
                    "queue: buffer holds `" ++ @typeName(Slot) ++ "` but the pipe sends `" ++ @typeName(In) ++
                        "`; declare the slots as `[N]" ++ @typeName(In) ++ "`",
                );
            }
            return struct {
                pub const Output = In;

                io: Io,
                buffer: if (Buffer == void) [capacity]In else void,
                channel: Io.Queue(In),

                const Self = @This();
                pub const zrx_boundary = {};

                pub fn init(self: *Self, op: *const Op, env: Env) void {
                    self.io = di.get(env, Io);
                    self.channel = .init(if (Buffer == void) &self.buffer else op.slots);
                }

                pub fn taskIo(self: *Self) Io {
                    return self.io;
                }

                pub fn push(self: *Self, item: In, _: anytype) !Flow {
                    self.channel.putOne(self.io, item) catch |err| switch (err) {
                        // The far side is done.
                        error.Closed => return .done,
                        error.Canceled => return error.Canceled,
                    };
                    return .more;
                }

                /// No more items will come: the task drains the buffer and
                /// then ends the stream for what follows.
                pub fn finish(self: *Self, _: anytype) !void {
                    self.channel.close(self.io);
                }

                /// The task of the far side. Returns when the near side has
                /// finished and the buffer is empty, or when `down` is done;
                /// fails with what `down` failed with.
                pub fn work(self: *Self, down: anytype) !void {
                    while (true) {
                        const item = self.channel.getOne(self.io) catch |err| switch (err) {
                            error.Closed => return,
                            error.Canceled => return error.Canceled,
                        };
                        if (try down.push(item) == .done) return;
                    }
                }

                /// The task is gone, or the run is over: a producer waiting
                /// for space, or pushing later, is answered `.done`, and the
                /// task runs out of input once the buffer is empty. Safe to
                /// call again and from any task.
                pub fn retire(self: *Self) void {
                    self.channel.close(self.io);
                }
            };
        }
    };
}

// ---------------------------------------------------------------------------
// branch
// ---------------------------------------------------------------------------

/// Ends the pipe by handing every item to each sub-pipe, in order, by direct
/// call. Every sub-pipe must terminate. Start a sub-pipe with `queue(n)` to
/// run it concurrently with its siblings.
pub fn branch(pipes: anytype) Dispatch(.branch, Branches(@TypeOf(pipes))) {
    var cases: Branches(@TypeOf(pipes)) = undefined;
    inline for (0..pipes.len) |i| cases[i] = .{ .pipe = core.normalizePipe("branch", pipes[i]) };
    return .{ .cases = cases };
}

/// A branch visits every case, and all its cases are unconditional.
fn Branches(comptime Given: type) type {
    @setEvalBranchQuota(di.quota);
    if (!di.isTuple(Given)) @compileError("branch: expected a tuple of pipes `.{ pipe(...), pipe(...) }`, got `" ++ @typeName(Given) ++ "`");
    const list = di.types(Given);
    if (list.len == 0) @compileError("branch: needs at least one sub-pipe");
    var cases: [list.len]type = undefined;
    for (list, 0..) |P, i| cases[i] = Case(null, core.NormalizedPipe("branch", P));
    return @Tuple(&cases);
}

// ---------------------------------------------------------------------------
// route
// ---------------------------------------------------------------------------

/// What a predicate found in an item, as an item: the value, and the item it
/// was found in. The pipe of a `when` whose predicate answers an optional is
/// given this. It is to a predicate what `Failed` is to an error path.
pub fn Found(comptime T: type, comptime Item: type) type {
    return struct { found: T, item: Item };
}

/// A `route` case: items for which `predicate(deps..., item)` holds go to
/// `sub`. A predicate that answers `bool` holds when it is true, and `sub` is
/// given the item. One that answers an optional holds when it finds a value,
/// as `if (predicate) |found|` does, and `sub` is given `Found(T, Item)`:
/// what was found, with the item.
pub fn when(comptime predicate: anytype, sub: anytype) Case(predicate, core.NormalizedPipe("when", @TypeOf(sub))) {
    return .{ .pipe = core.normalizePipe("when", sub) };
}

/// The final `route` case: items no earlier case took go to `sub`.
pub fn otherwise(sub: anytype) Case(null, core.NormalizedPipe("otherwise", @TypeOf(sub))) {
    return .{ .pipe = core.normalizePipe("otherwise", sub) };
}

fn Case(comptime case_predicate: anytype, comptime P: type) type {
    return struct {
        pipe: P,

        pub const predicate = case_predicate;
        pub const is_otherwise = @TypeOf(case_predicate) == @TypeOf(null);
        pub const Sub = P;
    };
}

/// Sends each item to the first case that takes it; an item no case takes is
/// dropped. Either every case terminates (and so does the route), or every
/// case emits the same item type and the pipe continues after the route.
pub fn route(cases: anytype) Dispatch(.route, Cases(@TypeOf(cases))) {
    return .{ .cases = cases };
}

fn isCase(comptime C: type) bool {
    return @typeInfo(C) == .@"struct" and @hasField(C, "pipe") and
        @hasDecl(C, "predicate") and C == Case(C.predicate, @FieldType(C, "pipe"));
}

fn Cases(comptime Given: type) type {
    @setEvalBranchQuota(di.quota);
    if (!di.isTuple(Given)) @compileError("route: expected a tuple of cases `.{ when(...), otherwise(...) }`, got `" ++ @typeName(Given) ++ "`");
    const list = di.types(Given);
    if (list.len == 0) @compileError("route: needs at least one case");
    for (list, 0..) |C, i| {
        if (!isCase(C)) @compileError(std.fmt.comptimePrint(
            "route: element {d} is not a case (got `{s}`); use when(predicate, pipe(...)) or otherwise(pipe(...))",
            .{ i, @typeName(C) },
        ));
        if (C.is_otherwise and i + 1 != list.len) @compileError("route: otherwise(...) must be the last case");
    }
    return @Tuple(list);
}

/// A case owns one chain. Broadcast and first match share construction,
/// demand tracking and teardown. Only first match can rejoin.
fn Dispatch(comptime kind: enum { branch, route }, comptime Cs: type) type {
    const cases = di.types(Cs);
    const n = cases.len;
    return struct {
        pub const zrx_meta = .{ .zrx = .{ .subpipes = .{ .get = children, .replace = replace } } };

        const Parts = blk: {
            var types: [n]type = undefined;
            for (cases, 0..) |C, i| types[i] = C.Sub;
            break :blk @Tuple(&types);
        };

        fn children(op: Op) Parts {
            var parts: Parts = undefined;
            inline for (op.cases, 0..) |case, i| parts[i] = case.pipe;
            return parts;
        }

        fn Replaced(T: type) type {
            var types: [n]type = undefined;
            for (cases, di.types(T), 0..) |C, P, i| types[i] = Case(C.predicate, P);
            return Dispatch(kind, @Tuple(&types));
        }

        fn replace(_: Op, parts: anytype) Replaced(@TypeOf(parts)) {
            var result: Replaced(@TypeOf(parts)) = undefined;
            inline for (parts, 0..) |part, i| result.cases[i] = .{ .pipe = part };
            return result;
        }

        pub const zrx_inspection = metadata.declare(@This(), .{ .emission = .dispatch, .stage = inspectedStage, .paths = inspectPaths });

        fn inspectPaths(g: anytype, start: usize, continues: bool) usize {
            var ends: [n]usize = undefined;
            for (cases, 0..) |C, i| {
                const arm = g.add(.{
                    .kind = if (kind == .branch) .arm else if (C.is_otherwise) .otherwise else .case,
                    .name = if (kind == .branch) "arm" else if (C.is_otherwise) "otherwise" else "case",
                    .declaration = if (kind == .branch) null else C,
                    .index = i,
                    .parents = &.{start},
                });
                ends[i] = g.pipe(C.Sub, arm, kind == .route and continues);
            }
            if (kind == .branch) return start;
            if (!cases[n - 1].is_otherwise) _ = g.add(.{ .kind = .path, .name = "no match: drop", .parents = &.{start} });
            return if (continues) g.add(.{ .kind = .join, .name = "rejoin", .parents = &ends }) else start;
        }

        cases: Cs,

        const Op = @This();
        pub const zrx_operator = @tagName(kind);

        fn ending(comptime T: type) []const u8 {
            return if (T == End) "terminates" else "emits `" ++ @typeName(T) ++ "`";
        }

        pub const Stage = metadata.Standalone(@This()).Stage;

        fn inspectedStage(comptime Env: type, comptime In: type) type {
            @setEvalBranchQuota(di.quota);
            var paths: [n]type = undefined;
            var predicates: [n]type = undefined;
            for (cases, 0..) |C, i| {
                predicates[i] = if (C.is_otherwise) void else di.Bound("when", C.predicate, Env, &.{In});
                const found = if (C.is_otherwise) null else transform.Finds("when", predicates[i].Return);
                paths[i] = metadata.stage(C.Sub, Env, if (found) |T| Found(T, In) else In);
                const T = paths[i].Output;
                if (kind == .branch and T != End) @compileError(std.fmt.comptimePrint(
                    "branch: sub-pipe {d} still emits `{s}`; every branch must end with a terminal operator such as forEach(...) or drain()",
                    .{ i, @typeName(T) },
                ));
                if (T != paths[0].Output) @compileError(std.fmt.comptimePrint(
                    "route: every case must end the same way (all terminate, or all emit one item type); case 0 {s} but case {d} {s}",
                    .{ ending(paths[0].Output), i, ending(T) },
                ));
                if (T != End and paths[i].has_boundary) @compileError(std.fmt.comptimePrint(
                    "route: case {d} rejoins the pipe, so it cannot contain a task boundary; put the boundary after the route",
                    .{i},
                ));
            }
            const First = paths[0].Output;
            const rejoins = First != End;
            const Paths = @Tuple(&paths);
            const Predicates = @Tuple(&predicates);
            return struct {
                pub const zrx_meta = .{ .zrx = .{ .chains = di.types(Paths) } };
                pub const Output = First;

                chains: Paths,
                tests: Predicates,
                live: [n]bool,
                demands: if (tracks_demand) [n]completion.Demand else void,
                /// The route wants no more items: no case does, or the pipe
                /// after it is done. Kept as one flag because it is asked
                /// ahead of the per-item work, where walking `live` instead
                /// makes the optimizer reshape the loop.
                done: if (kind == .route) bool else void,
                /// Set when the pipe after the route asked to stop.
                downstream_done: if (rejoins) bool else void,

                const Self = @This();

                /// The `down` given to a rejoining case: forwards and remembers `.done`.
                ///
                /// Once the pipe after the route is done, nothing is forwarded
                /// to it again, whenever the answer came (a case may emit as
                /// items flow or as the stream ends):
                /// - every case is marked as wanting no more, which `push`
                ///   already checks before handing a case an item;
                /// - with `guarded`, an emission is dropped: that is how cases
                ///   are finished, where each one still runs but what it
                ///   emits must not get past a pipe that is done.
                ///   (Checking the flag itself on every push as well would
                ///   cost nothing per item but makes the optimizer peel the loop.)
                fn Rejoin(comptime Down: type, comptime guarded: bool) type {
                    return struct {
                        down: Down,
                        route: *Self,

                        pub fn push(self: @This(), item: anytype) !Flow {
                            if (guarded and self.route.downstream_done) return .done;
                            if (try self.down.push(item) == .done) {
                                self.route.downstream_done = true;
                                self.route.live = @splat(false);
                                self.route.done = true;
                                return .done;
                            }
                            return .more;
                        }
                    };
                }

                fn Tail(comptime Down: type, comptime guarded: bool) type {
                    return if (rejoins) Rejoin(Down, guarded) else Closed;
                }

                fn tail(self: *Self, down: anytype, comptime guarded: bool) Tail(@TypeOf(down), guarded) {
                    return if (rejoins) .{ .down = down, .route = self } else .{};
                }

                /// Only terminal cases can hold a boundary.
                pub const has_boundary = core.anyBoundary(Paths);
                const tracks_demand = has_boundary and di.has(Env, completion.Track);

                pub fn Tasks(comptime _: type) type {
                    return if (rejoins) @Tuple(&.{}) else core.TasksOf(Paths, Closed);
                }

                pub fn tasks(self: *Self, down: anytype) Tasks(@TypeOf(down)) {
                    if (tracks_demand) return core.subPipeTasks(&self.chains, Closed{}, down.collector, &self.demands);
                    return if (rejoins) .{} else core.tasksOf(&self.chains, Closed{});
                }

                pub fn init(self: *Self, op: *const Op, env: Env) void {
                    self.live = @splat(true);
                    self.demands = if (tracks_demand) @splat(.{}) else {};
                    self.done = if (kind == .route) false else {};
                    self.downstream_done = if (rejoins) false else {};
                    inline for (0..n) |i| {
                        self.tests[i] = if (cases[i].is_otherwise) {} else .init(env);
                        self.chains[i].init(&op.cases[i].pipe, env);
                    }
                }

                pub fn push(self: *Self, item: In, down: anytype) !Flow {
                    // A completed route must not call another predicate.
                    if (kind == .route and self.done) return .done;
                    var wanted = false;
                    inline for (cases, 0..) |C, i| {
                        if (kind == .branch) {
                            try self.send(i, item, down);
                            wanted = wanted or self.live[i];
                        } else if (comptime di.types(Paths)[i].Input != In) {
                            if (try lift(self.tests[i].call(.{item}))) |found| {
                                try self.send(i, .{ .found = found, .item = item }, down);
                                return if (self.done) .done else .more;
                            }
                        } else if (C.is_otherwise or try lift(self.tests[i].call(.{item}))) {
                            try self.send(i, item, down);
                            return if (self.done) .done else .more;
                        }
                    }
                    return if (kind == .route or wanted) .more else .done;
                }

                fn send(self: *Self, comptime i: usize, value: di.types(Paths)[i].Input, down: anytype) !void {
                    if (!self.live[i]) return;
                    if (try self.chains[i].push(value, self.tail(down, false)) == .more) return;
                    self.live[i] = false;
                    if (tracks_demand) self.demands[i].complete();
                    if (kind == .route) {
                        inline for (0..n) |k| if (self.live[k]) return;
                        self.done = true;
                    }
                }

                pub fn finish(self: *Self, down: anytype) !void {
                    inline for (0..n) |i| try self.chains[i].finish(self.tail(down, true));
                }
            };
        }
    };
}
