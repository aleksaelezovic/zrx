//! A source is a value whose type declares `Item` and
//! `run(self, env, out) !void`. It pushes to `out` until it has nothing
//! more or is answered `.done`.
const std = @import("std");
const Io = std.Io;
const di = @import("di.zig");

const core = @import("pipe.zig");
const Input = core.Input;

pub fn isSource(S: type) bool {
    return @typeInfo(S) == .@"struct" and @hasDecl(S, "Item") and @hasDecl(S, "run");
}

pub fn fromSlice(items: anytype) Slice(std.meta.Elem(@TypeOf(items))) {
    return .{ .items = items };
}

fn Slice(T: type) type {
    return struct {
        pub const Item = T;
        items: []const T,

        pub inline fn run(self: *const @This(), _: anytype, out: anytype) !void {
            for (self.items) |item| if (try out.push(item) == .done) return;
        }
    };
}

/// `f` is given its dependencies and then `out`, which it pushes `T` to.
pub fn fromProducer(T: type, comptime f: anytype) Producer(T, f) {
    return .{};
}

fn Producer(T: type, comptime f: anytype) type {
    return struct {
        pub const Item = T;

        pub fn run(_: *const @This(), env: anytype, out: anytype) !void {
            const Call = di.Bound(f, &.{@TypeOf(out)});
            const call = Call.init(env);
            return call.call(.{out});
        }
    };
}

/// Runs every source on a task of its own. They take turns at the pipe.
pub fn merge(sources: anytype) Merge(@TypeOf(sources)) {
    return .{ .sources = sources };
}

fn Merge(Sources: type) type {
    if (!di.isTuple(Sources) or di.types(Sources).len == 0)
        @compileError("merge expects a tuple of at least one source, found " ++ @typeName(Sources));
    const inputs = di.types(Sources);
    for (inputs) |S| {
        if (!isSource(S)) @compileError("merge expects sources, found " ++ @typeName(S));
        if (S.Item != inputs[0].Item)
            @compileError("merge expects sources of one item type, found " ++ @typeName(inputs[0].Item) ++ " and " ++ @typeName(S.Item));
    }
    return struct {
        pub const Item = inputs[0].Item;
        // Not `Sources`: a field of a literal's type can be comptime, and
        // a task is given a pointer to its source.
        sources: @Tuple(inputs),

        pub fn run(self: *const @This(), env: anytype, out: anytype) !void {
            if (inputs.len == 1) return self.sources[0].run(env, out);
            const io = di.get(env, Io);
            const Join = Input(inputs.len, true);
            const Turn = struct {
                io: Io,
                stop: core.Stop,
                join: Join = .{},

                // The pipe is done. A sibling learns it from its next
                // push, or from the stop signal if it waits for one.
                pub fn stopInput(turn: *@This()) void {
                    turn.stop.demand.withdraw(turn.io);
                }
            };
            var turn: Turn = .{ .io = io, .stop = di.get(env, core.Stop) };
            const Gate = Join.Port(Turn, @TypeOf(out));
            const Feeds = comptime blk: {
                var list: [inputs.len]type = undefined;
                for (inputs, &list) |S, *T| T.* = Feed(S, @TypeOf(env), Gate);
                break :blk @Tuple(&list);
            };
            var feeds: Feeds = undefined;
            inline for (0..inputs.len) |i| feeds[i] = .{
                .source = &self.sources[i],
                .env = env,
                .gate = Join.connect(&turn, out),
            };
            var supervisor: core.Scope = .{ .io = io, .demand = turn.stop.demand };
            try supervisor.run(feeds);
        }
    };
}

fn Feed(S: type, Env: type, Gate: type) type {
    return struct {
        source: *const S,
        env: Env,
        gate: Gate,

        pub fn run(self: @This(), _: *core.Scope) !void {
            return self.source.run(self.env, self.gate);
        }

        /// A sibling has failed: this source is answered `.done` from now
        /// on, also if it never waits and so is never cancelled.
        pub fn abort(self: @This()) void {
            self.gate.owner.join.close();
        }
    };
}
