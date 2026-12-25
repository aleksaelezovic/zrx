const std = @import("std");
const assert = @import("../assert.zig");
const pipes = @import("../pipe.zig");
const Flow = pipes.Flow;

pub fn Branch(In: type, comptime spec: pipes.Paths) type {
    const paths = spec.items;
    var types: [paths.len]type = undefined;
    for (paths, 0..) |path, i| types[i] = path.Instance(In);
    const Out: ?type = if (spec.names) |names| Tagged(names, &types) else commonOutput(&types);
    const Children = @Tuple(&types);

    return struct {
        const Self = @This();
        pub const Output = Out;

        children: Children = std.mem.zeroInit(Children, .{}),
        live: [paths.len]bool = @splat(true),
        downstream_done: bool = false,

        pub fn push(self: *Self, item: In, down: anytype) Flow {
            if (self.downstream_done) return .done;
            var flow: Flow = .done;
            inline for (&self.children, &self.live, 0..) |*child, *live, i| {
                if (live.*) {
                    live.* = child.push(item, self.join(i, down)) == .more;
                    if (self.downstream_done) return .done;
                    if (live.*) flow = .more;
                }
            }
            return flow;
        }

        pub fn finishSinks(self: *Self) void {
            inline for (&self.children) |*child| pipes.finishSinks(child);
        }

        pub fn finish(self: *Self, down: anytype) void {
            inline for (&self.children, self.live, 0..) |*child, live, i| {
                const Child = @TypeOf(child.*);
                if (self.downstream_done) {
                    pipes.finishSinks(child);
                } else if (live or pipes.finishOnStop(Child)) {
                    child.finish(self.join(i, down));
                }
            }
        }

        fn join(self: *Self, comptime i: usize, down: anytype) Join(i, @TypeOf(down)) {
            return .{ .down = down, .branch = self };
        }

        // A path can end locally. A stop from the shared consumer ends all paths.
        fn Join(comptime i: usize, Down: type) type {
            return struct {
                down: Down,
                branch: *Self,

                pub fn push(self: @This(), item: anytype) Flow {
                    if (self.branch.downstream_done) return .done;
                    const value = if (spec.names) |names| @unionInit(Out.?, names[i], item) else item;
                    const flow = self.down.push(value);
                    if (flow == .done) self.branch.downstream_done = true;
                    return flow;
                }
            };
        }
    };
}

fn commonOutput(comptime types: []const type) ?type {
    var output: ?type = null;
    for (types) |Child| {
        const T = Child.Output orelse continue;
        if (output) |U| assert.sameOutput(U, T);
        output = T;
    }
    return output;
}

fn Tagged(comptime names: []const [:0]const u8, comptime types: []const type) type {
    var payloads: [names.len]type = undefined;
    for (names, types, 0..) |name, Child, i| payloads[i] = assert.emitting(name, Child.Output);
    const Tag = std.math.IntFittingRange(0, names.len - 1);
    const Which = @Enum(Tag, .exhaustive, names, &std.simd.iota(Tag, names.len));
    return @Union(.auto, Which, names, &payloads, &@splat(.{}));
}
