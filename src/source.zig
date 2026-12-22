//! A source is a value whose type declares `Item` and
//! `run(self, ctx) !void`. Use `ctx.get` and `ctx.call` for dependencies.
//! Stop producing when `ctx.push(item)` answers `.done`.
const std = @import("std");
const core = @import("pipe.zig");
const di = @import("di.zig");
const types = @import("utils.zig");

pub fn fromSlice(items: anytype) Slice(std.meta.Elem(@TypeOf(items))) {
    return .{ .items = items };
}

fn Slice(T: type) type {
    return struct {
        pub const Item = T;
        items: []const T,

        pub fn run(self: *const @This(), ctx: anytype) !void {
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
    return .{ .sources = sources };
}

fn Merge(Sources: type) type {
    if (!types.isTuple(Sources) or types.fields(Sources).len == 0)
        @compileError("merge expects a tuple of at least one source, found " ++ @typeName(Sources));
    const Values = di.Values(Sources);
    const inputs = types.fields(Values);
    for (inputs) |S| {
        if (!types.isSource(S)) @compileError("merge expects sources, found " ++ @typeName(S));
        if (S.Item != inputs[0].Item)
            @compileError("merge expects sources of one item type, found " ++ @typeName(inputs[0].Item) ++ " and " ++ @typeName(S.Item));
    }
    return struct {
        pub const zrx_resource = Merged;
        sources: Sources,

        pub fn acquire(self: @This(), out: *Merged, ctx: anytype) !void {
            try di.acquireAll(self.sources, &out.sources, ctx, null);
        }

        pub fn release(self: @This(), out: *Merged, ctx: anytype) void {
            di.releaseAll(self.sources, &out.sources, ctx, null);
        }

        const Merged = struct {
            pub const Item = inputs[0].Item;
            pub const threaded = inputs.len > 1 or types.threaded(inputs[0]);
            // Give each task a stable address, even for comptime tuple fields.
            sources: Values,

            pub fn run(self: *@This(), ctx: anytype) !void {
                if (inputs.len == 1) return self.sources[0].run(ctx);
                var join: core.Join(inputs.len, true) = .{};
                try core.runTasks(ctx, launch, .{ self, &join });
            }

            fn launch(tasks: anytype, ctx: anytype, self: *@This(), join: anytype) !void {
                inline for (0..inputs.len) |i|
                    try tasks.spawn(produce, .{ &self.sources[i], join.to(i, ctx) });
            }

            fn produce(source: anytype, ctx: anytype) !void {
                try source.run(ctx);
            }
        };
    };
}
