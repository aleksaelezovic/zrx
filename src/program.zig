//! Programs: a source bound to a terminated pipe, run with its dependencies.
const std = @import("std");
const Io = std.Io;
const di = @import("di.zig");
const core = @import("pipe.zig");
const resources = @import("resources.zig");
const tasks = @import("tasks.zig");
const completion = @import("completion.zig");
const End = core.End;

pub fn isSource(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "zrx_source");
}

pub fn isProgram(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "zrx_program");
}

/// One source feeding an operator tuple or a constructed pipe. It must terminate.
/// Nothing happens until `run`.
pub fn program(source: anytype, pipeline: anytype) Program(@TypeOf(source), core.NormalizedPipe("program", @TypeOf(pipeline)), @Tuple(&.{})) {
    return .{ .source = source, .pipe = core.normalizePipe("program", pipeline), .bindings = .{} };
}

pub fn Program(comptime S: type, comptime P: type, comptime Bindings: type) type {
    @setEvalBranchQuota(di.quota);
    if (!isSource(S)) @compileError("program: the first argument must be a source such as fromSlice(...), got `" ++ @typeName(S) ++ "`");
    return struct {
        source: S,
        pipe: P,
        bindings: Bindings,

        pub const zrx_program = {};

        const Self = @This();

        /// Gives this program defaults: bindings `run` uses unless it is
        /// given one that provides the same type.
        pub fn provide(self: *const Self, bindings: anytype) Program(S, P, Joined(Bindings, @TypeOf(bindings))) {
            return .{ .source = self.source, .pipe = self.pipe, .bindings = self.bindings ++ bindings };
        }

        /// Runs with the given bindings, values and resources alike, and
        /// with the defaults they do not replace. It returns nothing: a
        /// run whose failure nobody takes does not compile.
        pub fn run(self: *const Self, deps: anytype) void {
            return whole("program", execute(self, self.bindings, deps, .bindings));
        }

        pub const zrx_own: Own = .{};

        /// What a `system` calls for its members: `env` is an environment
        /// that is already resolved, so every element of it is a value,
        /// whatever its type looks like. The defaults still apply.
        fn runResolved(self: *const Self, env: anytype, comptime rescued: bool) !void {
            return execute(self, self.bindings, env, if (rescued) .rescued else .values);
        }

        fn runBound(self: *const Self, env: anytype, comptime _: bool) !void {
            const Env = @TypeOf(env);
            const Pipeline = P.Stage(Env, S.Item);
            if (Pipeline.Output != End) @compileError(
                "program: the pipe must terminate, but it still emits `" ++ @typeName(Pipeline.Output) ++
                    "`; end it with forEach(...), drain() or another terminal operator",
            );

            if (comptime !Pipeline.has_boundary) return Pipeline.drive(&self.pipe, env, &self.source, core.Closed{});

            const tracks_demand = comptime completion.sourceWantsStop(S);
            const stage_env = if (tracks_demand) di.extend(env, completion.Track{}) else env;
            const Chain = P.Stage(@TypeOf(stage_env), S.Item);
            var chain: Chain = undefined;
            chain.init(&self.pipe, stage_env);
            const entry = chain.entry(core.Closed{});
            const Entry = @TypeOf(entry);

            // Run the source task on the first boundary's Io.
            // Its own dependencies determine where it waits.
            var signal: if (tracks_demand) completion.Signal else void = undefined;
            var root: if (tracks_demand) completion.Demand else void = if (tracks_demand) .{ .signal = &signal } else {};
            var nodes: if (tracks_demand) [di.types(Chain.Tasks(core.Closed)).len]completion.Demand else void = undefined;
            var slots: []completion.Demand = if (tracks_demand) &nodes else &.{};
            const segments = chain.collect(core.Closed{}, if (tracks_demand) .{ .owner = &root, .nodes = &slots } else null);
            const io = segments[0].io();
            // Wake the producer through the Io it waits on.
            if (tracks_demand) signal = .{ .io = if (comptime di.has(Env, Io)) di.get(env, Io) else io };
            const source_env = if (tracks_demand) di.extend(env, completion.Stop{ .signal = &signal }) else env;
            const feed: Feed(S, @TypeOf(source_env), Entry) = .{ .source = &self.source, .env = source_env, .entry = entry, .on = io };
            var scope: tasks.Scope = .{};
            return scope.run(io, .{feed} ++ segments);
        }
    };
}

/// Programs and systems both run inside the scope of their bindings.
fn execute(target: anytype, defaults: anytype, given: anytype, comptime input: resources.Input) !void {
    const Body = struct {
        target: @TypeOf(target),

        pub fn call(body: @This(), env: anytype, comptime rescued: bool) !void {
            return body.target.runBound(env, rescued);
        }
    };
    return resources.run(defaults, given, input, Body{ .target = target });
}

/// The end of a run: `result` is what it came to, and there must be nothing
/// left in it to fail with. What is left is named, so that it can be taken.
fn whole(comptime who: []const u8, result: anytype) void {
    const Left = @typeInfo(@TypeOf(result)).error_union.error_set;
    const names = comptime @typeInfo(Left).error_set.error_names orelse @compileError(
        who ++ ": this run can fail with any error, because a handler or a source of it returns `anyerror`, and `run` returns nothing; " ++
            "bind a rescue that takes every error: `rescue(handler)` with `fn (deps..., err: anyerror) void`",
    );
    if (comptime names.len != 0) @compileError(left: {
        // In alphabetical order: the order of an inferred set is the
        // compiler's, and differs from one build mode to the next.
        var sorted = names[0..].*;
        for (1..sorted.len) |i| {
            var at = i;
            while (at > 0 and std.mem.lessThan(u8, sorted[at], sorted[at - 1])) : (at -= 1) {
                std.mem.swap([:0]const u8, &sorted[at], &sorted[at - 1]);
            }
        }
        var text: []const u8 = who ++ ": this run can still fail with ";
        for (sorted, 0..) |error_name, i| text = text ++ (if (i == 0) "" else ", ") ++ "`error." ++ error_name ++ "`";
        break :left text ++ ", and `run` returns nothing; take it in the pipe (`recover`, `attempt`, `orElse`) or bind a `rescue(handler)` whose handler takes it";
    });
    result catch |err| switch (err) {};
}

fn Joined(comptime A: type, comptime B: type) type {
    if (!di.isTuple(B)) @compileError("program.provide: expected a tuple of bindings such as `.{ logger }`");
    return resources.Bindings(@Tuple(di.types(A) ++ di.types(B)));
}

/// Segment 0 of a program whose pipe has a task boundary, as a member of a
/// `tasks.Scope`: the source and the stages up to the first boundary. Its
/// work is the source; its end is the end of the stream for those stages.
fn Feed(comptime S: type, comptime Env: type, comptime Entry: type) type {
    return struct {
        source: *const S,
        env: Env,
        entry: Entry,
        on: Io,

        pub fn io(feed: @This()) Io {
            return feed.on;
        }

        pub fn run(feed: @This()) !void {
            return feed.entry.feed(feed.source, feed.env);
        }

        pub fn end(feed: @This()) !void {
            return feed.entry.finish();
        }
    };
}

/// Several programs (or systems) run together with the same dependencies,
/// each as a task (see `tasks.Scope`). Returns when all have completed; the
/// first failure cancels the rest. With more than one member, `std.Io` must
/// be among the dependencies and able to run tasks concurrently
/// (`error.ConcurrencyUnavailable` otherwise).
pub fn system(programs: anytype) System(Programs(@TypeOf(programs))) {
    var out: Programs(@TypeOf(programs)) = undefined;
    inline for (0..programs.len) |i| out[i] = programs[i];
    return .{ .programs = out };
}

fn Programs(comptime Given: type) type {
    @setEvalBranchQuota(di.quota);
    if (!di.isTuple(Given)) @compileError("system: expected a tuple of programs `.{ a, b }`, got `" ++ @typeName(Given) ++ "`");
    const list = di.types(Given);
    if (list.len == 0) @compileError("system: needs at least one program");
    for (list, 0..) |P, i| if (!isProgram(P)) @compileError(std.fmt.comptimePrint(
        "system: element {d} is not a program (got `{s}`); build one with program(source, pipe(...))",
        .{ i, @typeName(P) },
    ));
    return @Tuple(list);
}

pub fn System(comptime Ps: type) type {
    const members = di.types(Ps);
    return struct {
        programs: Ps,

        pub const zrx_program = {};

        /// Runs with the given bindings. A resource among them is acquired
        /// once, around all the programs. Like a program's `run`, it
        /// returns nothing.
        pub fn run(self: *const @This(), deps: anytype) void {
            return whole("system", execute(self, .{}, deps, .bindings));
        }

        pub const zrx_own: Own = .{};

        /// A system inside a system: nothing is left to resolve.
        fn runResolved(self: *const @This(), env: anytype, comptime rescued: bool) !void {
            return self.runBound(env, rescued);
        }

        /// `rescued`: whether a rescue stands outside this system. Its
        /// programs are told, and leave their own out.
        fn runBound(self: *const @This(), env: anytype, comptime rescued: bool) !void {
            const Env = @TypeOf(env);
            if (members.len == 1) return runMember(&self.programs[0], env, rescued);
            if (comptime !di.has(Env, Io)) @compileError("system: needs `std.Io` to run programs together; pass `io` to `run(.{ io, ... })`");

            const list = comptime blk: {
                var types: [members.len]type = undefined;
                for (members, 0..) |P, i| types[i] = Member(P, Env, rescued);
                break :blk types;
            };
            var group: @Tuple(&list) = undefined;
            inline for (0..members.len) |i| group[i] = .{ .program = &self.programs[i], .env = env };
            var scope: tasks.Scope = .{};
            return scope.run(di.get(env, Io), group);
        }
    };
}

fn Member(comptime P: type, comptime Env: type, comptime rescued: bool) type {
    return struct {
        program: *const P,
        env: Env,

        pub fn run(self: @This()) !void {
            return runMember(self.program, self.env, rescued);
        }
    };
}

/// Marks the programs and systems of this file, as the type of their
/// `zrx_own`. The type is private to this file, so no runnable of a
/// caller's own carries the mark, whatever it names its declarations: a
/// `runResolved` of theirs is theirs, and so is a `zrx_own`.
const Own = struct {};

pub fn isOwn(comptime M: type) bool {
    return @typeInfo(M) == .@"struct" and @hasDecl(M, "zrx_own") and @TypeOf(M.zrx_own) == Own;
}

/// Hands a member the environment its system resolved. A program or system
/// of this library takes it as resolved values. Any other runnable (a type
/// with `zrx_program` and `run`) is given the tuple itself, as `run` always
/// was, and never sees how this library marks one.
fn runMember(member: anytype, env: anytype, comptime rescued: bool) !void {
    const M = @TypeOf(member.*);
    return if (comptime isOwn(M)) member.runResolved(env, rescued) else member.run(env);
}
