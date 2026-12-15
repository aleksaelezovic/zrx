//! Programs: a source bound to a terminated pipe, run with its dependencies.
const metadata = @import("inspection/metadata.zig");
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

        pub const zrx_program: Own(@This()) = .{};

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

        /// What a `system` calls for its members: `env` is an environment
        /// that is already resolved, so every element of it is a value,
        /// whatever its type looks like. The defaults still apply.
        fn runResolved(self: *const Self, env: anytype, comptime rescued: bool) !void {
            return execute(self, self.bindings, env, if (rescued) .rescued else .values);
        }

        fn execution(Env: type) type {
            const Pipeline = metadata.stage(P, Env, S.Item);
            if (Pipeline.Output != End) @compileError(
                "program: the pipe must terminate, but it still emits `" ++ @typeName(Pipeline.Output) ++
                    "`; end it with forEach(...), drain() or another terminal operator",
            );

            return struct {
                pub const segmented = Pipeline.has_boundary;
                pub const tracked = segmented and completion.sourceWantsStop(S);
                pub const Chain = if (tracked) metadata.stage(P, di.Extend(Env, completion.Track), S.Item) else Pipeline;
            };
        }

        fn runBound(self: *const Self, env: anytype, comptime _: bool) !void {
            const Env = @TypeOf(env);
            const plan = execution(Env);
            const Chain = plan.Chain;
            if (comptime !plan.segmented) return Chain.drive(&self.pipe, env, &self.source, core.Closed{});

            const tracks_demand = plan.tracked;
            const stage_env = if (tracks_demand) di.extend(env, completion.Track{}) else env;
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

/// The uninstrumented chains in declaration order. No bindings are acquired.
pub fn specialize(App: type, Bindings: type) []const type {
    var result: Chains = .{};
    visit(App, Bindings, .bindings, &.{}, &result);
    return result.items;
}

const Chains = struct {
    items: []const type = &.{},

    fn accept(c: *Chains, _: type, Chain: ?type, _: []const usize) void {
        c.items = c.items ++ .{Chain.?};
    }
};

/// One specialization walk for layout, diagnostics and run validation.
/// With no binding types a visitor sees only declarations.
pub fn visit(App: type, Given: ?type, input: resources.Input, path: []const usize, visitor: anytype) void {
    @setEvalBranchQuota(di.quota);
    if (!isOwn(App)) {
        if (@TypeOf(visitor) == *Chains) @compileError("meta.specialize: use a zrx program or a system of zrx programs");
        if (path.len == 0) @compileError("expected a zrx program or system");
        return;
    }
    if (@hasField(App, "pipe")) {
        if (@TypeOf(visitor) == *Validation and metadata.validator(@FieldType(App, "pipe")) == null) return;
        const Chain = if (Given) |G| App.execution(resources.Resolved(@FieldType(App, "bindings"), G, input).Env).Chain else null;
        return visitor.accept(App, Chain, path);
    }
    if (Given) |G| {
        const R = resources.Resolved(@Tuple(&.{}), G, input);
        for (App.checkedMembers(R.Env), 0..) |M, i|
            visit(M, R.Env, if (R.rescued) .rescued else .values, path ++ .{i}, visitor);
    } else {
        for (di.types(@FieldType(App, "programs")), 0..) |M, i|
            visit(M, null, input, path ++ .{i}, visitor);
    }
}

const Validation = struct {
    errors: []const u8 = "",

    fn accept(v: *Validation, App: type, Chain: ?type, path: []const usize) void {
        const V = metadata.validator(@FieldType(App, "pipe")).?;
        const errors = V.errors(App, Chain.?, path);
        if (errors.len != 0) v.errors = if (v.errors.len == 0) errors else v.errors ++ "\n" ++ errors;
    }

    fn check(App: type, Given: type) void {
        var v: Validation = .{};
        visit(App, Given, .bindings, &.{}, &v);
        if (v.errors.len != 0) @compileError(v.errors);
    }
};

/// Programs and systems both run inside the scope of their bindings.
fn execute(target: anytype, defaults: anytype, given: anytype, comptime input: resources.Input) !void {
    if (comptime input == .bindings) comptime Validation.check(@TypeOf(target.*), @TypeOf(given));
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
        std.mem.sort([:0]const u8, &sorted, {}, errorBefore);
        var text: []const u8 = who ++ ": this run can still fail with ";
        for (sorted, 0..) |error_name, i| text = text ++ (if (i == 0) "" else ", ") ++ "`error." ++ error_name ++ "`";
        break :left text ++ ", and `run` returns nothing; take it in the pipe (`recover`, `attempt`, `orElse`) or bind a `rescue(handler)` whose handler takes it";
    });
    result catch |err| switch (err) {};
}

fn errorBefore(_: void, a: [:0]const u8, b: [:0]const u8) bool {
    return std.mem.lessThan(u8, a, b);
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
    return .{ .programs = programs };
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

        pub const zrx_program: Own(@This()) = .{};

        /// Runs with the given bindings. A resource among them is acquired
        /// once, around all the programs. Like a program's `run`, it
        /// returns nothing.
        pub fn run(self: *const @This(), deps: anytype) void {
            return whole("system", execute(self, .{}, deps, .bindings));
        }

        /// A system inside a system: nothing is left to resolve.
        fn runResolved(self: *const @This(), env: anytype, comptime rescued: bool) !void {
            return self.runBound(env, rescued);
        }

        fn checkedMembers(Env: type) []const type {
            if (members.len > 1 and !di.has(Env, Io)) @compileError("system: needs `std.Io` to run programs together; pass `io` to `run(.{ io, ... })`");
            return members;
        }

        /// `rescued`: whether a rescue stands outside this system. Its
        /// programs are told, and leave their own out.
        fn runBound(self: *const @This(), env: anytype, comptime rescued: bool) !void {
            const Env = @TypeOf(env);
            const checked = comptime checkedMembers(Env);
            if (checked.len == 1) return runMember(&self.programs[0], env, rescued);

            const list = comptime blk: {
                var types: [checked.len]type = undefined;
                for (checked, 0..) |P, i| types[i] = Member(P, Env, rescued);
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

// The declaration opts into the runnable contract. Only a mark bound
// to this exact type selects our internal resolved-environment path.
fn Own(T: type) type {
    return struct {
        const Owner = T;
    };
}

pub fn isOwn(comptime M: type) bool {
    return isProgram(M) and @TypeOf(M.zrx_program) == Own(M);
}

/// Hands a member the environment its system resolved. A program or system
/// of this library takes it as resolved values. Any other runnable (a type
/// with `zrx_program` and `run`) is given the tuple itself, as `run` always
/// was, and never sees how this library marks one.
fn runMember(member: anytype, env: anytype, comptime rescued: bool) !void {
    const M = @TypeOf(member.*);
    return if (comptime isOwn(M)) member.runResolved(env, rescued) else member.run(env);
}
