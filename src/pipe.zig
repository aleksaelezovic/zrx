//! Pipes: operators composed into one statically typed push chain.
//!
//! ## The operator contract
//!
//! An operator is a value whose type declares:
//!
//!     pub const zrx_operator = "map";                           // name for diagnostics
//!     pub fn Stage(comptime Env: type, comptime In: type) type
//!
//! Stage checks the input and dependencies and returns a struct with:
//!
//!     pub const Output = T;                                    // sent on, or End
//!     pub fn init(self: *Stage, op: *const Op, env: Env) void   // optional in-place construction
//!     pub fn push(self: *Stage, item: In, down: anytype) !Flow
//!     pub fn finish(self: *Stage, down: anytype) !void   // optional: the stream ended; last chance to push
//!
//! `down.push(value)` hands a value to the rest of the pipe and returns `Flow`.
//! `Env` and `In` are known when the stage type is built, so every check and
//! every call is resolved at compile time. A pipe is itself an operator, which
//! is all that nesting a pipe in a pipe means.
//!
//! The chain constructs each stage in place with `init`, or with `.{}` when
//! omitted. A stage may declare `pub const Storage = T` for a separate
//! buffer. Its `init` receives a fourth argument, a `*T` to uninitialized
//! storage that stays in place for the stage's lifetime. At a normal end,
//! `finish` runs in stream order. The program owns acquired dependencies.
//!
//! ## Task boundaries
//!
//! A stage that hands its items to another task (e.g. `queue`) splits the pipe into
//! *segments*: what comes before it runs on one task, what follows it on the
//! stage's own. Such a stage also declares:
//!
//!     pub const zrx_boundary = {};
//!     pub fn work(self: *Stage, down: anytype) !void  // feeds `down` or coordinates auxiliary tasks until the segment ends
//!     pub fn retire(self: *Stage) void                // from now on `push` answers `.done` and `work` runs out
//!     pub fn taskIo(self: *Stage) Io                  // the `Io` its task is started and joined on
//!
//! Its `push` hands an item over and its `finish` says that no more will come.
//! The end of the stream then travels with the data: `finish` runs in order up
//! to and including a boundary, on the task that pushed into it; the boundary's
//! task, once `work` has returned, finishes the stages after it up to the next
//! one. No task finishes another's stages. A program runs every such task and
//! the source under one `tasks.Scope` within its resource bindings.
//!
//! Nobody is left waiting on a boundary. `retire` is called by the boundary's
//! own task when `work` is over, however it ended (the input ran out, `down`
//! was done, it failed, it was cancelled), and by the task that supervises
//! the run when the run is over without success. So it may be called more
//! than once and from another task than the one in `work`, and it must not
//! wait. `work` itself only returns. What a segment's end means, and in
//! which order others get to see it, is decided in one place for every
//! task: `tasks.Scope`.
//!
//! A stage that holds sub-pipes (`branch`, `route`) says which tasks they need:
//!
//!     pub const has_boundary: bool                     // whether a sub-pipe has a boundary
//!     pub fn Tasks(comptime Down: type) type           // `TasksOf` its chains
//!     pub fn tasks(self: *Stage, down: anytype) Tasks(@TypeOf(down))
//!
//! A boundary may also declare `Tasks` and `tasks` for auxiliary members of
//! the same scope. They receive its downstream handle and share its demand
//! node. Its `work` coordinates their completion before the segment ends.
//!
//! Keeping it free: return `down.push(x)` directly, or compare its result and
//! return a constant (`if (try down.push(x) == .done) return .done;`). Do not
//! store a `Flow` and later choose between it and a constant: `E!Flow` travels
//! through memory until inlining removes it, and that shape stops the
//! optimizer from doing so. `zig build zero-overhead` guards the operators here.
const metadata = @import("inspection/metadata.zig");
const std = @import("std");
const Io = std.Io;
const di = @import("di.zig");
const completion = @import("completion.zig");

/// What a push tells its caller: keep sending, or stop because nothing
/// downstream wants more. A stage that returned `.done` may still be pushed
/// to (by trailing emissions upstream) and keeps answering `.done`.
pub const Flow = enum { more, done };

/// The `Output` of a terminal operator: nothing flows past it.
pub const End = opaque {};

/// The `down` given to stages of a terminated pipe. It has no `push`.
pub const Closed = struct {};

pub fn isOperator(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "zrx_operator");
}

fn operatorName(comptime Op: type) []const u8 {
    if (!di.accepts([]const u8, @TypeOf(Op.zrx_operator)))
        @compileError("pipe: set `pub const zrx_operator` to the operator name and move `Out` into `Stage` as `pub const Output`");
    return Op.zrx_operator;
}

pub fn isPipe(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasField(T, "ops") and T == Pipe(@FieldType(T, "ops"));
}

inline fn isBoundary(comptime S: type) bool {
    return @hasDecl(S, "zrx_boundary");
}

/// Whether any stage in the tuple is or contains a task boundary.
pub fn anyBoundary(comptime Chains: type) bool {
    @setEvalBranchQuota(di.quota);
    for (di.types(Chains)) |C| {
        if (isBoundary(C) or (@hasDecl(C, "has_boundary") and C.has_boundary)) return true;
    }
    return false;
}

/// Size once and fill in order. Concatenating at every step materializes
/// one intermediate type list per prefix of the pipe.
fn Joined(comptime parts: []const []const type) type {
    var len: usize = 0;
    for (parts) |part| len += part.len;
    var fields: [len]type = undefined;
    var at: usize = 0;
    for (parts) |part| {
        @memcpy(fields[at..][0..part.len], part);
        at += part.len;
    }
    return @Tuple(&fields);
}

/// The tasks of the chains in the tuple type `Chains`, each of which pushes
/// into a `Tail`: what a stage with sub-pipes declares as its `Tasks`.
pub fn TasksOf(comptime Chains: type, comptime Tail: type) type {
    @setEvalBranchQuota(di.quota);
    const chains = di.types(Chains);
    var parts: [chains.len][]const type = undefined;
    for (chains, &parts) |C, *part| part.* = di.types(C.Tasks(Tail));
    return Joined(&parts);
}

/// The tasks of `chains`, a pointer to a tuple of chains: what a stage with
/// sub-pipes returns from its `tasks`.
pub fn tasksOf(chains: anytype, tail: anytype) TasksOf(@typeInfo(@TypeOf(chains)).pointer.child, @TypeOf(tail)) {
    return subPipeTasks(chains, tail, null, &.{});
}

pub fn subPipeTasks(chains: anytype, tail: anytype, collector: ?completion.Collector, demands: []completion.Demand) TasksOf(@typeInfo(@TypeOf(chains)).pointer.child, @TypeOf(tail)) {
    const Chains = @typeInfo(@TypeOf(chains)).pointer.child;
    var out: TasksOf(Chains, @TypeOf(tail)) = undefined;
    comptime var next = 0;
    inline for (0..comptime di.types(Chains).len) |i| {
        const inner = if (collector) |collect| child: {
            const demand = &demands[i];
            collect.owner.addConsumer(demand);
            break :child chains[i].collect(tail, .{ .owner = demand, .nodes = collect.nodes });
        } else chains[i].tasks(tail);
        inline for (0..comptime di.types(@TypeOf(inner)).len) |k| {
            out[next] = inner[k];
            next += 1;
        }
    }
    return out;
}

/// Pipe-taking APIs accept an operator tuple or an already constructed pipe.
/// Both forms use the same pipe representation and validation.
pub fn NormalizedPipe(comptime who: []const u8, comptime Given: type) type {
    @setEvalBranchQuota(di.quota);
    if (isPipe(Given)) return Given;
    if (di.isTuple(Given)) return Pipe(Operators(Given));
    if (isOperator(Given)) @compileError(
        who ++ ": got a single operator `" ++ operatorName(Given) ++ "`; wrap it in a tuple `.{ " ++ operatorName(Given) ++ "(...) }` or pass a pipe",
    );
    @compileError(who ++ ": expected an operator tuple `.{ ... }` or `pipe(.{ ... })`, got `" ++ @typeName(Given) ++ "`");
}

pub fn normalizePipe(comptime who: []const u8, given: anytype) NormalizedPipe(who, @TypeOf(given)) {
    if (comptime isPipe(@TypeOf(given))) return given;
    return pipe(given);
}

/// `try lift(x)` works whether or not `x` is an error union.
pub fn Lifted(comptime R: type) type {
    return if (@typeInfo(R) == .error_union) R else error{}!R;
}

pub inline fn lift(result: anytype) Lifted(@TypeOf(result)) {
    return result;
}

/// Composes operators left to right. `pipe(.{ a, pipe(.{ b, c }), d })` is
/// exactly `pipe(.{ a, b, c, d })`: a nested pipe is spliced in.
pub fn pipe(operators: anytype) Pipe(Operators(@TypeOf(operators))) {
    var ops: Operators(@TypeOf(operators)) = undefined;
    comptime var at = 0;
    inline for (operators) |op| {
        const part = if (comptime isPipe(@TypeOf(op))) op.ops else .{op};
        inline for (part) |child| {
            ops[at] = child;
            at += 1;
        }
    }
    return .{ .ops = ops };
}

fn Operators(comptime Given: type) type {
    @setEvalBranchQuota(di.quota);
    if (!di.isTuple(Given)) @compileError("pipe: expected a tuple of operators `.{ ... }`, got `" ++ @typeName(Given) ++ "`");
    const given = di.types(Given);
    if (given.len == 0) @compileError("pipe: a pipe needs at least one operator");
    var parts: [given.len][]const type = undefined;
    for (given, 0..) |Op, i| {
        if (!isOperator(Op)) @compileError(std.fmt.comptimePrint(
            "pipe: element {d} is not an operator (got `{s}`); a pipe holds operators such as map(...), filter(...) or another pipe",
            .{ i, @typeName(Op) },
        ));
        const name = operatorName(Op);
        if (!std.meta.hasFn(Op, "Stage")) @compileError(name ++ ": declare `pub fn Stage(comptime Env: type, comptime In: type) type`");
        parts[i] = if (isPipe(Op)) di.types(@FieldType(Op, "ops")) else &[_]type{Op};
    }
    return Joined(&parts);
}

pub fn Pipe(comptime Ops: type) type {
    return struct {
        ops: Ops,

        pub const zrx_operator = "pipe";

        pub const zrx_inspection = metadata.declare(@This(), .{
            .stage = inspectedStage,
            .validator = metadata.validators(Ops),
        });
        pub const Stage = metadata.Standalone(@This()).Stage;

        fn inspectedStage(comptime Env: type, comptime In: type) type {
            return Plan(Ops, Env, In);
        }
    };
}

/// Specialize once, left to right. Each stage names the next input, so
/// the stage types alone describe the pipe, including its final output.
fn Plan(comptime Ops: type, comptime Env: type, comptime In: type) type {
    @setEvalBranchQuota(di.quota);
    const ops = di.types(Ops);
    const n = ops.len;
    const stages = blk: {
        var list: [n]type = undefined;
        for (ops, 0..) |Op, i| {
            const name = Op.zrx_operator;
            const Item = if (i == 0) In else list[i - 1].Output;
            if (Item == End) @compileError(std.fmt.comptimePrint(
                "pipe: `{s}` at position {d} comes after the terminal operator `{s}`; nothing flows past a terminal operator",
                .{ name, i, if (i == 0) "upstream" else ops[i - 1].zrx_operator },
            ));
            const S = metadata.stage(Op, Env, Item);
            if (!@hasDecl(S, "Output") or @TypeOf(S.Output) != type)
                @compileError(name ++ ": declare `pub const Output` in the stage with the emitted type, or `zrx.End` for a terminal");
            if (@hasDecl(S, "Storage") and !@hasDecl(S, "init"))
                @compileError(name ++ ": a stage with `Storage` needs `pub fn init(self: *Stage, op: *const Op, env: Env, storage: *Storage) void`");
            if (@hasDecl(Op, "Provides") or @hasDecl(S, "provide") or @hasDecl(S, "deinit"))
                @compileError(name ++ ": bind and release resources with `Program.provide`");
            if (@hasDecl(S, "flush"))
                @compileError(name ++ ": flush output inside `push` or `finish`");
            list[i] = S;
        }
        break :blk list;
    };

    return struct {
        const Self = @This();
        const tracks_demand = di.has(Env, completion.Track);
        pub const PipeType = Pipe(Ops);
        pub const StageTypes = stages;
        pub const Input = In;
        pub const Output = stages[n - 1].Output;
        pub const has_boundary = anyBoundary(States);

        // A stored sub-pipe owns both. A program allocates them separately
        // so indexing a buffer leaves the stage's counters in registers.
        const States = @Tuple(&stages);
        const Buffers = struct {
            slots: blk: {
                @setEvalBranchQuota(di.quota);
                var types: [n]type = undefined;
                for (stages, 0..) |S, i| types[i] = if (@hasDecl(S, "Storage")) S.Storage else void;
                break :blk @Tuple(&types);
            },
        };
        states: States,
        buffers: Buffers,

        pub fn init(self: *Self, op: *const Pipe(Ops), env: Env) void {
            initStages(&self.states, &self.buffers, op, env);
        }

        /// One synchronous source, from initialization through the last
        /// emission. Both whole programs and per-item pipes use this path.
        pub fn drive(op: *const Pipe(Ops), env: Env, source: anytype, tail: anytype) !void {
            var states: States = undefined;
            var buffers: Buffers = undefined;
            initStages(&states, &buffers, op, env);
            const first: Cursor(@TypeOf(tail), 0) = .{ .states = &states, .tail = tail };
            const deps = if (comptime completion.sourceWantsStop(@TypeOf(source.*))) di.extend(env, completion.Stop{}) else env;
            try first.feed(source, deps);
            return first.finish();
        }

        fn initStages(states: *States, buffers: *Buffers, op: *const Pipe(Ops), env: Env) void {
            inline for (stages, 0..) |S, i| {
                const state = &states[i];
                if (@hasDecl(S, "Storage")) {
                    state.init(&op.ops[i], env, &buffers.slots[i]);
                } else if (@hasDecl(S, "init")) {
                    state.init(&op.ops[i], env);
                } else state.* = .{};
            }
        }

        pub fn entry(self: *Self, tail: anytype) Cursor(@TypeOf(tail), 0) {
            return .{ .states = &self.states, .tail = tail };
        }

        pub fn push(self: *Self, item: In, tail: anytype) !Flow {
            return self.entry(tail).push(item);
        }

        pub fn finish(self: *Self, tail: anytype) !void {
            return self.entry(tail).finish();
        }

        // A segment needs only the shared states and the tail. Keep the
        // cursor local to run and end so computing the task list doesn't
        // specialize every downstream cursor or store its collector.
        pub fn Tasks(comptime Tail: type) type {
            @setEvalBranchQuota(di.quota);
            var parts: [n][]const type = undefined;
            for (0..n, &parts) |j, *part| {
                const Stage = stages[j];
                const inner: []const type = if (@hasDecl(Stage, "Tasks")) di.types(Stage.Tasks(Cursor(Tail, j + 1))) else &.{};
                part.* = if (isBoundary(Stage)) &[_]type{Segment(Tail, j)} ++ inner else inner;
            }
            return Joined(&parts);
        }

        pub fn tasks(self: *Self, tail: anytype) Tasks(@TypeOf(tail)) {
            return self.collect(tail, null);
        }

        // Fill the tuple in stream order, each segment followed by its
        // auxiliary tasks. Building a tuple for every suffix kept all
        // intermediate copies on the stack.
        pub fn collect(self: *Self, tail: anytype, parent: ?completion.Collector) Tasks(@TypeOf(tail)) {
            var members: Tasks(@TypeOf(tail)) = undefined;
            var collector = parent;
            comptime var pos = 0;
            inline for (stages, 0..) |S, j| {
                const boundary = isBoundary(S);
                if (boundary) {
                    members[pos] = .{
                        .states = &self.states,
                        .tail = tail,
                        .demand = if (tracks_demand) if (collector) |*c| c.addSegment() else null else {},
                    };
                    pos += 1;
                }
                if (!@hasDecl(S, "Tasks")) continue;

                var down: Cursor(@TypeOf(tail), j + 1) = .{ .states = &self.states, .tail = tail };
                if (tracks_demand) down.collector = collector;
                const before = if (collector) |c| c.owner.consumers.raw else 0;
                const inner = self.states[j].tasks(down);
                // Keep input live for extensions without demand tracking.
                // Auxiliary tasks already share their boundary's demand.
                if (tracks_demand and !boundary and inner.len != 0) {
                    if (collector) |c| {
                        if (c.owner.consumers.raw == before) c.owner.consumers.raw += 1;
                    }
                }
                inline for (0..inner.len) |k| {
                    members[pos] = inner[k];
                    pos += 1;
                }
            }
            return members;
        }

        /// The suffix starting at i. Advancing changes the type alone.
        /// An item can cross into the tail. Finishing stops at a boundary
        /// or at the end of this pipe, leaving the tail to its owner.
        fn Cursor(comptime Tail: type, comptime i: usize) type {
            return struct {
                states: *States,
                tail: Tail,
                collector: if (tracks_demand) ?completion.Collector else void = if (tracks_demand) null else {},

                const Here = @This();
                const S = if (i == n) void else stages[i];
                const boundary = isBoundary(S);
                const Next = Cursor(Tail, i + 1);

                fn next(here: Here) Next {
                    return .{ .states = here.states, .tail = here.tail };
                }

                // Only a fresh pipe has the entire input available. A
                // stage may narrow that exact source in place of pushing
                // through it. Keep finish rooted at the original cursor.
                pub fn feed(here: Here, source: anytype, env: anytype) !void {
                    if (i < n and @hasDecl(S, "zrx_narrow") and S.zrx_narrow == @TypeOf(source.*)) {
                        const narrowed = here.states[i].narrow(source);
                        return here.next().feed(&narrowed, env);
                    }
                    return source.run(env, here);
                }

                pub fn push(here: Here, item: if (i == 0) In else stages[i - 1].Output) !Flow {
                    if (i == n) return here.tail.push(item);
                    return here.states[i].push(item, here.next());
                }

                pub fn finish(here: Here) !void {
                    if (i == n) return;
                    if (@hasDecl(S, "finish")) try here.states[i].finish(here.next());
                    if (!boundary) try here.next().finish();
                }
            };
        }

        fn Segment(comptime Tail: type, comptime j: usize) type {
            return struct {
                states: *States,
                tail: Tail,
                demand: if (tracks_demand) ?*completion.Demand else void,

                pub fn io(segment: @This()) Io {
                    return segment.states[j].taskIo();
                }

                pub fn run(segment: @This()) !void {
                    const Next = Cursor(Tail, j + 1);
                    const down: Next = .{ .states = segment.states, .tail = segment.tail };
                    if (tracks_demand) {
                        if (segment.demand) |demand| {
                            var done = false;
                            try segment.states[j].work(ObserveDone(Next, stages[j].Output){ .down = down, .done = &done });
                            if (done) demand.complete();
                            return;
                        }
                    }
                    return segment.states[j].work(down);
                }

                pub fn retire(segment: @This()) void {
                    segment.states[j].retire();
                }

                pub fn end(segment: @This()) !void {
                    const down: Cursor(Tail, j + 1) = .{ .states = segment.states, .tail = segment.tail };
                    return down.finish();
                }
            };
        }
    };
}

fn ObserveDone(comptime Downstream: type, comptime Item: type) type {
    return struct {
        down: Downstream,
        done: *bool,

        pub fn push(self: @This(), item: Item) !Flow {
            if (try self.down.push(item) == .done) {
                self.done.* = true;
                return .done;
            }
            return .more;
        }
    };
}
