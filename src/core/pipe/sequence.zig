const std = @import("std");
const runtime = @import("../workers.zig");
const assert = @import("../assert.zig");
const utils = @import("../utils.zig");
const pipes = @import("../pipe.zig");
const Pipe = pipes.Pipe;
const Flow = pipes.Flow;

pub fn pipe(comptime ops: anytype) Pipe {
    comptime assert.pipe(@TypeOf(ops));

    return .{ .pipe = utils.normalize(ops) };
}

// Append on the consumer side of a task boundary, including nested joins.
pub fn Continuation(Out: ?type, Tail: type, comptime rest: []const Pipe) type {
    return if (Tail == void) Sequence(assert.input(Out), rest) else Tail.Then(rest);
}

pub fn Sequence(In: type, comptime children: []const Pipe) type {
    // A bare worker has an empty body until a continuation is attached.
    if (children.len == 0) return pipes.transform(Identity).Instance(In);
    const stages = stageTypes(In, children);
    // A boundary already tracks its own stop. With no prefix to close, it
    // can serve directly as the sequence instance.
    if (stages.len == 1 and runtime.tasks(stages[0]) != 0) return stages[0];
    const last = stages.len - 1;
    const Stages = @Tuple(stages);

    return struct {
        const Self = @This();
        pub const Output = stages[last].Output;
        pub const tasks = runtime.tasks(stages[last]);

        children: Stages,
        // Number of leading stages closed to input. Sinks still need to flush.
        closed_stages: usize = 0,

        pub fn Then(comptime rest: []const Pipe) type {
            return Sequence(In, children ++ rest);
        }

        pub fn init(di: anytype) Self {
            return .{ .children = utils.initChildren(Stages, di) };
        }

        pub fn start(self: *Self, input: *runtime.Demand, down: anytype) std.Io.ConcurrentError!void {
            try self.children[last].start(input, down);
        }

        pub fn retired(self: *const Self) bool {
            return self.children[last].retired();
        }

        pub fn push(self: *Self, item: In, down: anytype) Flow {
            if (self.closed_stages != 0) return .done;
            return self.at(0, down).push(item);
        }

        pub fn close(self: *Self, _: Flow, down: anytype) void {
            if (tasks != 0 and self.retired()) self.closed_stages = stages.len;
            const closed = @TypeOf(down) == pipes.End and Output != null;
            inline for (&self.children, 0..) |*child, i| {
                // The stage that stopped may still owe values to the next stage.
                if (closed or (i != last and i + 1 < self.closed_stages))
                    child.close(.done, pipes.End{})
                else
                    child.close(if (i < self.closed_stages) .done else .more, self.at(i + 1, down));
            }
            self.closed_stages = stages.len;
        }

        fn at(self: *Self, comptime i: usize, down: anytype) Next(i, @TypeOf(down)) {
            if (i == stages.len) return down;
            return .{ .path = self, .down = down };
        }

        fn Next(comptime i: usize, Down: type) type {
            if (i == stages.len) return Down;
            return struct {
                path: *Self,
                down: Down,

                pub fn push(next: @This(), item: anytype) Flow {
                    const path = next.path;
                    const flow = path.children[i].push(item, path.at(i + 1, next.down));
                    if (flow == .done) path.closed_stages = @max(path.closed_stages, i + 1);
                    return flow;
                }
            };
        }
    };
}

// Adjacent synchronous stages share one stop position, including nested groups.
fn stageTypes(In: type, children: []const Pipe) []const type {
    var types: []const type = &.{};
    var item: ?type = In;
    var steps = children;
    while (steps.len != 0) {
        const child = steps[0];
        steps = steps[1..];
        if (child == .pipe) {
            steps = child.pipe ++ steps;
            continue;
        }

        const S = child.Instance(assert.input(item));
        item = S.Output;
        // A worker and its producer cannot share a mutable stop position.
        if (runtime.tasks(S) != 0 and steps.len != 0) {
            // Key the continuation by the values, independent of its offset.
            const rest = steps[0..steps.len].*;
            return types ++ &[_]type{S.Then(&rest)};
        }
        types = types ++ &[_]type{S};
    }
    return types;
}

const Identity = struct {
    pub fn apply(_: *@This(), item: anytype) pipes.Emit(@TypeOf(item)) {
        return .{ .one = item };
    }
};
