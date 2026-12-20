const std = @import("std");
const Io = std.Io;
const di = @import("di.zig");
const runtime = @import("scope.zig");
const Connection = @import("pipe.zig").Connection;

pub fn fromSlice(items: anytype) Slice(std.meta.Elem(@TypeOf(items))) {
    return .{ .items = items };
}

fn Slice(T: type) type {
    return struct {
        pub const name = "fromSlice";
        pub const Item = T;
        pub const stoppable = false;
        items: []const T,

        pub inline fn run(self: *const @This(), _: anytype, out: anytype) !void {
            for (self.items) |item| if (try out.push(item) == .done) return;
        }
    };
}

pub fn fromProducer(T: type, comptime f: anytype) Producer(T, f) {
    return .{};
}

fn Producer(T: type, comptime f: anytype) type {
    return struct {
        pub const name = "fromProducer";
        pub const Item = T;
        pub const stoppable = for (@typeInfo(@TypeOf(f)).@"fn".param_types) |param| {
            if (param == runtime.Stop) break true;
        } else false;

        pub fn run(_: *const @This(), env: anytype, out: anytype) !void {
            const Call = di.Bound(f, &.{@TypeOf(out)});
            const call = Call.init(env);
            return call.call(.{out});
        }
    };
}

pub fn merge(sources: anytype) Merge(@TypeOf(sources)) {
    return .{ .sources = sources };
}

fn Merge(Sources: type) type {
    const inputs = di.types(Sources);
    if (inputs.len == 0) @compileError("merge needs at least one source");
    for (inputs) |S| if (S.Item != inputs[0].Item) @compileError("merge requires one item type");
    return struct {
        pub const name = "merge";
        pub const Item = inputs[0].Item;
        pub const stoppable = for (inputs) |S| {
            if (@hasDecl(S, "stoppable") and S.stoppable) break true;
        } else false;
        sources: @Tuple(inputs),

        pub fn run(self: *const @This(), env: anytype, out: anytype) !void {
            if (inputs.len == 1) return self.sources[0].run(env, out);
            const io = di.get(env, Io);
            var scope: runtime.Scope = .{ .io = io };
            const Join = Connection(inputs.len, true);
            const Turn = struct {
                io: Io,
                scope: *runtime.Scope,
                join: Join = .{},

                pub fn stopInput(owner: *@This()) void {
                    owner.scope.stop();
                }
            };
            var turn: Turn = .{ .io = io, .scope = &scope };
            const Gate = Join.Port(Turn, @TypeOf(out));
            const Jobs = comptime blk: {
                var list: [inputs.len]type = undefined;
                for (inputs, &list) |S, *T| T.* = Feed(S, @TypeOf(env), Gate);
                break :blk @Tuple(&list);
            };
            var jobs: Jobs = undefined;
            inline for (0..inputs.len) |i| jobs[i] = .{
                .source = &self.sources[i],
                .env = env,
                .gate = Join.connect(&turn, out),
            };
            try scope.run(jobs);
        }
    };
}

fn Feed(S: type, Env: type, Gate: type) type {
    return struct {
        source: *const S,
        env: Env,
        gate: Gate,

        pub fn run(self: @This(), _: *runtime.Scope) !void {
            return self.source.run(self.env, self.gate);
        }
    };
}
