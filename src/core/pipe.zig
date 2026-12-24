//! A pipe is a compile-time description. Each run supplies its own state.
const std = @import("std");
const linear = @import("transform.zig");
const workers = @import("worker.zig");
const sources = @import("source.zig");
const Cancellation = sources.Cancellation;
const di = @import("di.zig");
const check = @import("check.zig");

pub fn Step(T: type) type {
    return union(enum) {
        item: T,
        end,
        pub const Item = T;
    };
}

pub const Pipe = struct {
    implementation: type,
    metadata: Metadata = .{},

    pub const init = linear.init;
    pub const step = linear.fromStep;

    pub fn withMetadata(comptime self: Pipe, comptime key: []const u8, comptime value: anytype) Pipe {
        const Entry = struct {
            const name = key;
            const data = value;
        };
        var result = self;
        result.metadata.entries = &[_]type{Entry} ++ self.metadata.entries;
        return result;
    }

    pub fn push(comptime self: Pipe, state: anytype, input: anytype, env: anytype, out: anytype) void {
        self.implementation.push(state, input, env, out);
    }

    pub fn stopped(comptime self: Pipe, state: anytype) bool {
        return self.implementation.stopped(state);
    }

    pub fn run(comptime self: Pipe, source: anytype, deps: anytype) !void {
        @setEvalBranchQuota(100_000);
        const Source = di.Value(@TypeOf(source));
        const Deps = @TypeOf(deps);
        comptime {
            if (@typeInfo(Source) != .@"struct" or !@hasDecl(Source, "Item") or !@hasDecl(Source, "run"))
                @compileError("run expects a source first, such as fromSlice(items), found " ++ @typeName(Source));
            if (!isTuple(Deps)) @compileError("run expects a tuple of dependencies, found " ++ @typeName(Deps));
            const T = self.implementation.Output(Source.Item, di.Env(Deps));
            check.assertHandled(T, null);
            if (T != void) @compileError("run needs a pipe that ends in a sink, and this one emits " ++
                @typeName(T) ++ ": end it with forEach(handler) or drain()");
        }
        var env: di.Env(Deps) = undefined;
        return di.bind(&env, deps, @splat(false), start, .{ self.implementation, source });
    }

    fn start(env: anytype, Op: type, source: anytype) !void {
        const Source = di.Value(@TypeOf(source));
        const Env = @TypeOf(env.*);
        if (comptime Env.has(*Cancellation)) if (env.get(*Cancellation).isCanceled()) return error.Canceled;

        var src: Source = undefined;
        try di.acquire(source, &src, env);
        defer di.release(source, &src, env);

        const up = sources.SourceRun(Source){ .src = &src };
        try workers.run(Op, @as(*const Env, env), &up);
        if (comptime Env.has(*Cancellation)) if (env.get(*Cancellation).isCanceled()) return error.Canceled;
    }
};

// Newest first so replacing a key can also change its value type.
const Metadata = struct {
    entries: []const type = &.{},

    fn lookup(comptime self: Metadata, comptime key: []const u8) type {
        for (self.entries) |Entry| if (std.mem.eql(u8, Entry.name, key)) return Entry;
        return struct {
            const data = null;
        };
    }

    pub fn get(comptime self: Metadata, comptime key: []const u8) @TypeOf(self.lookup(key).data) {
        return self.lookup(key).data;
    }
};

/// The first child becomes the source for the rest of the pipe.
pub fn pipe(comptime ops: anytype) Pipe {
    @setEvalBranchQuota(100_000);
    const children = comptime pipes(ops, .pipe);
    return Pipe.init(Sequence(&children)).withMetadata("name", "pipe");
}

fn Sequence(comptime children: []const Pipe) type {
    const A = children[0].implementation;
    if (children.len == 1) return A;
    const B = Sequence(children[1..]);
    return struct {
        pub const parallel = A.parallel or B.parallel;

        pub fn Output(In: type, Env: type) type {
            const T = A.Output(In, Env);
            if (T == void) {
                const name = children[0].metadata.get("name");
                const label: []const u8 = if (@typeInfo(@TypeOf(name)) == .pointer) name else "this pipe";
                @compileError("nothing can follow " ++ label ++ ": it is a sink");
            }
            return B.Output(T, Env);
        }

        pub inline fn run(env: anytype, up: anytype, out: anytype) !void {
            const Prefix = struct {
                pub const Item = A.Output(@TypeOf(up.*).Item, @TypeOf(env.*));
                source: @TypeOf(up),

                // Leave a call between adjacent user-defined inline run functions.
                pub fn run(self: @This(), deps: anytype, down: anytype) !void {
                    return A.run(deps, self.source, down);
                }
            };
            return B.run(env, &Prefix{ .source = up }, out);
        }
    };
}

pub fn isTuple(T: type) bool {
    return @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple;
}

pub const Kind = enum { pipe, branch, route };

pub fn pipes(comptime ops: anytype, comptime kind: Kind) [ops.len]Pipe {
    if (!isTuple(@TypeOf(ops)) or ops.len == 0)
        @compileError(@tagName(kind) ++ " expects a tuple of at least one pipe, found " ++ @typeName(@TypeOf(ops)));
    var children: [ops.len]Pipe = undefined;
    for (ops, 0..) |op, i| {
        const is_case = @typeInfo(@TypeOf(op)) == .@"struct" and @hasField(@TypeOf(op), "predicate");
        if (kind == .route) {
            if (!is_case)
                @compileError("route expects cases: wrap each pipe in when(predicate, pipe) or otherwise(pipe)");
            if (@TypeOf(op.predicate) == @TypeOf(null) and i + 1 < ops.len)
                @compileError("otherwise takes every item, so no case after it is reached: put it last");
        } else if (is_case) @compileError("branch gives every path each item: use route for when and otherwise");
        children[i] = normalize(if (kind == .route) op.pipe else op);
    }
    return children;
}

pub fn normalize(comptime child: anytype) Pipe {
    if (@TypeOf(child) == Pipe) return child;
    if (isTuple(@TypeOf(child))) return pipe(child);
    @compileError("expected a pipe or a tuple of pipes, found " ++ @typeName(@TypeOf(child)));
}
