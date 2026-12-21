//! A source is a value whose type declares `Item` and
//! `run(self, ctx) !void`. Use `ctx.get` and `ctx.call` for dependencies.
//! Stop producing when `ctx.push(item)` answers `.done`.
const std = @import("std");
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

        // Inlining the slice loop keeps take(5) as one loop on Zig 0.17.0.
        pub inline fn run(self: *const @This(), ctx: anytype) !void {
            for (self.items) |item| if (try ctx.push(item) == .done) return;
        }
    };
}

/// `f` receives its dependencies followed by the context for pushing `T`.
pub fn fromProducer(T: type, comptime f: anytype) Producer(T, f) {
    return .{};
}

fn Producer(T: type, comptime f: anytype) type {
    return struct {
        pub const Item = T;

        pub fn run(_: *const @This(), ctx: anytype) !void {
            return ctx.call(f, .{ctx});
        }
    };
}

/// Runs every source on a task of its own. They take turns at the pipe.
pub fn merge(sources: anytype) Merge(@TypeOf(sources)) {
    var result: Merge(@TypeOf(sources)) = undefined;
    inline for (sources, 0..) |source, i| {
        if (comptime !di.isResource(@TypeOf(source))) result.sources[i] = source;
    }
    return result;
}

const Marker = opaque {};

fn Merge(Sources: type) type {
    if (!types.isTuple(Sources) or types.fields(Sources).len == 0)
        @compileError("merge expects a tuple of at least one source, found " ++ @typeName(Sources));
    var inputs: [types.fields(Sources).len]type = undefined;
    for (types.fields(Sources), 0..) |provider, i| {
        const S = di.Value(provider);
        inputs[i] = S;
        if (!types.isSource(S)) @compileError("merge expects sources, found " ++ @typeName(S));
        if (S.Item != inputs[0].Item)
            @compileError("merge expects sources of one item type, found " ++ @typeName(inputs[0].Item) ++ " and " ++ @typeName(S.Item));
    }
    const resolved = inputs;
    return struct {
        pub const zrx_merge = Marker;

        pub fn provider(comptime i: usize) ?di.Resource(resolved[i]) {
            if (!di.isResource(types.fields(Sources)[i])) return null;
            return @as(Sources, undefined)[i];
        }

        pub const Item = resolved[0].Item;
        pub const threaded = resolved.len > 1 or types.threaded(resolved[0]);
        // Give each task a stable address, even for comptime tuple fields.
        sources: @Tuple(&resolved),

        pub fn run(self: *@This(), ctx: anytype) !void {
            if (resolved.len == 1) return self.sources[0].run(ctx);
            var join: core.Join(resolved.len, true) = .{};
            try core.runTasks(ctx, launch, .{ self, &join });
        }

        fn launch(tasks: anytype, ctx: anytype, self: *@This(), join: anytype) !void {
            inline for (0..resolved.len) |i|
                try tasks.spawn(produce, .{ &self.sources[i], join.to(i, ctx) });
        }

        fn produce(source: anytype, ctx: anytype) !void {
            try source.run(ctx);
        }
    };
}

// Keep every input alive until the whole pipe has drained. A queued item
// can borrow from its source even after that source has returned from run.
pub fn acquire(source: anytype, dest: anytype, ctx: anytype) !void {
    try di.acquire(source, dest, ctx);
    errdefer di.release(source, dest, ctx);
    try acquireInputs(dest, ctx);
}

pub fn release(source: anytype, dest: anytype, ctx: anytype) void {
    releaseInputs(dest, ctx, null);
    di.release(source, dest, ctx);
}

fn isMerge(S: type) bool {
    return @hasDecl(S, "zrx_merge") and @TypeOf(S.zrx_merge) == type and S.zrx_merge == Marker;
}

fn acquireInputs(src: anytype, ctx: anytype) !void {
    const S = @TypeOf(src.*);
    if (comptime !isMerge(S)) return;
    var count: usize = 0;
    errdefer releaseInputs(src, ctx, count);
    inline for (&src.sources, 0..) |*child, i| {
        if (comptime S.provider(i)) |r|
            try acquire(r, child, ctx)
        else
            try acquireInputs(child, ctx);
        count += 1;
    }
}

fn releaseInputs(src: anytype, ctx: anytype, count: ?usize) void {
    const S = @TypeOf(src.*);
    if (comptime !isMerge(S)) return;
    inline for (0..src.sources.len) |n| {
        const i = src.sources.len - 1 - n;
        if (i < (count orelse src.sources.len)) {
            releaseInputs(&src.sources[i], ctx, null);
            if (comptime S.provider(i)) |r| di.release(r, &src.sources[i], ctx);
        }
    }
}
