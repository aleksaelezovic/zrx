//! A source is a value whose type declares `Item` and
//! `run(self, ctx, out) !void`. It pushes to `out` until it has nothing
//! more or is answered `.done`.
const std = @import("std");
const Io = std.Io;
const di = @import("di.zig");

const core = @import("pipe.zig");
const types = @import("utils.zig");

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

        pub fn run(_: *const @This(), ctx: anytype, out: anytype) !void {
            return ctx.call(f, .{out});
        }
    };
}

/// Runs every source on a task of its own. They take turns at the pipe.
pub fn merge(sources: anytype) Merge(@TypeOf(sources)) {
    return .{ .sources = sources };
}

fn Merge(Sources: type) type {
    if (!types.isTuple(Sources) or types.fields(Sources).len == 0)
        @compileError("merge expects a tuple of at least one source, found " ++ @typeName(Sources));
    const inputs = types.fields(Sources);
    for (inputs) |S| {
        if (!types.isSource(S)) @compileError("merge expects sources, found " ++ @typeName(S));
        if (S.Item != inputs[0].Item)
            @compileError("merge expects sources of one item type, found " ++ @typeName(inputs[0].Item) ++ " and " ++ @typeName(S.Item));
    }
    return struct {
        pub const Item = inputs[0].Item;
        pub const threaded = inputs.len > 1 or types.threaded(inputs[0]);
        // Give each task a stable address, even for comptime tuple fields.
        sources: @Tuple(inputs),

        pub fn run(self: *const @This(), ctx: anytype, out: anytype) !void {
            if (inputs.len == 1) return self.sources[0].run(ctx, out);
            var join = core.Join(inputs.len, true).init(ctx);
            try core.runTasks(join.io, ctx.get(core.Stop), launch, .{ self, ctx, &join, out });
        }

        fn launch(tasks: anytype, self: *const @This(), ctx: anytype, join: anytype, out: anytype) !void {
            inline for (0..inputs.len) |i| try tasks.spawn(feed, .{ &self.sources[i], ctx, join.to(i, out) });
        }

        fn feed(source: anytype, ctx: anytype, out: anytype) !void {
            try source.run(ctx, out);
        }
    };
}

/// The source sees a single push. Only a pipe with workers also launches
/// its source as a task, so one error can cancel the whole group.
pub fn Feed(Source: type, Target: type, Env: type) type {
    return struct {
        const Self = @This();
        pub const threaded = types.threaded(Target);
        const check_stop = threaded or types.threaded(Source);
        src: *const Source,
        target: *Target,
        ctx: struct {
            deps: *const Env,

            pub const get = di.get;
            pub const call = di.call;

            pub fn stop(ctx: @This(), io: Io) void {
                ctx.get(core.Stop).stop(io);
            }
        },

        pub fn push(self: *const Self, item: Source.Item) !core.Flow {
            // A synchronous source is told to stop by the return value alone.
            if (check_stop and self.ctx.get(core.Stop).requested()) return .done;
            return self.target.push(item, self.ctx);
        }

        pub fn stop(self: *const Self, io: Io) void {
            self.ctx.stop(io);
        }

        pub fn launch(tasks: anytype, self: *const Self, p: anytype) !void {
            try core.create(self.target, p, tasks, self.ctx);
            try tasks.spawn(run, .{ self, &tasks.aborted });
        }

        fn run(self: *const Self, aborted: *Io.Event) !void {
            try self.src.run(self.ctx, self);
            if (!aborted.isSet()) try self.target.finish(self.ctx);
        }
    };
}
