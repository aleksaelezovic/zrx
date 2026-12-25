const std = @import("std");
const assert = @import("../assert.zig");
const pipes = @import("../pipe.zig");
const Pipe = pipes.Pipe;
const Flow = pipes.Flow;

pub fn Sequence(In: type, comptime children: []const Pipe) type {
    const stages = stageTypes(In, children);
    const Stages = @Tuple(stages);

    return struct {
        const Self = @This();
        pub const Output = stages[stages.len - 1].Output;
        pub const has_children = true;

        children: Stages = std.mem.zeroInit(Stages, .{}),
        // Number of leading stages closed to input. Sinks still need finish().
        closed_stages: usize = 0,

        pub fn push(self: *Self, item: In, down: anytype) Flow {
            if (self.closed_stages != 0) return .done;
            return self.at(0, down).push(item);
        }

        pub fn finish(self: *Self, down: anytype) void {
            const closed = @TypeOf(down) == pipes.End and Output != null;
            inline for (&self.children, 0..) |*child, i| {
                // A stopped group may still have children with pending output.
                const stopped = i < self.closed_stages and !stages[i].has_children;
                if (closed or stopped)
                    child.finish(pipes.End{})
                else
                    child.finish(self.at(i + 1, down));
            }
            self.closed_stages = stages.len;
        }

        fn at(self: *Self, comptime i: usize, down: anytype) Next(i, @TypeOf(down)) {
            return .{ .path = self, .down = down };
        }

        fn Next(comptime i: usize, Down: type) type {
            return struct {
                path: *Self,
                down: Down,

                pub fn push(next: @This(), item: anytype) Flow {
                    if (i == stages.len) return next.down.push(item);

                    const path = next.path;
                    const flow = path.children[i].push(item, path.at(i + 1, next.down));
                    if (flow == .done) path.closed_stages = @max(path.closed_stages, i + 1);
                    return flow;
                }
            };
        }
    };
}

// Adjacent sequences share a single stop position, even across nested groups.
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
        types = types ++ &[_]type{S};
        item = S.Output;
    }
    return types;
}
