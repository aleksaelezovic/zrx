const std = @import("std");
const assert = @import("../assert.zig");
const utils = @import("../utils.zig");
const pipes = @import("../pipe.zig");
const Pipe = pipes.Pipe;
const Flow = pipes.Flow;

pub const Paths = struct {
    items: []const Pipe,
    names: ?[]const [:0]const u8 = null,
};

/// Visit open paths in order. In a tuple, sinks consume their own items and
/// the other paths emit one common type. A tuple of only sinks is terminal.
/// Named paths must all emit and produce a tagged union keyed by field name.
pub fn branch(comptime paths: anytype) Pipe {
    comptime assert.branch(@TypeOf(paths));

    if (@typeInfo(@TypeOf(paths)).@"struct".is_tuple)
        return .{ .branch = .{ .items = utils.normalize(paths) } };
    return .{ .branch = normalizeNamed(paths) };
}

pub fn Branch(In: type, comptime spec: Paths) type {
    const paths = spec.items;
    var types: [paths.len]type = undefined;
    for (paths, 0..) |path, i| types[i] = path.Instance(In);
    const Out: ?type = if (spec.names) |names| Tagged(names, &types) else commonOutput(&types);
    const Children = @Tuple(&types);

    return struct {
        const Self = @This();
        pub const Output = Out;

        children: Children,
        inputs: [paths.len]Flow = @splat(.more),
        downstream_done: bool = false,

        pub fn init(di: anytype) Self {
            return .{ .children = utils.initChildren(Children, di) };
        }

        pub fn push(self: *Self, item: In, down: anytype) Flow {
            if (self.downstream_done) return .done;
            var flow: Flow = .done;
            inline for (&self.children, &self.inputs, 0..) |*child, *input, i| {
                if (input.* == .more) {
                    input.* = child.push(item, self.join(i, down));
                    if (self.downstream_done) return .done;
                    if (input.* == .more) flow = .more;
                }
            }
            return flow;
        }

        pub fn close(self: *Self, _: Flow, down: anytype) void {
            inline for (&self.children, 0..) |*child, i| {
                if (@TypeOf(down) == pipes.End or self.downstream_done)
                    child.close(.done, pipes.End{})
                else
                    child.close(self.inputs[i], self.join(i, down));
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
        if (output) |U| assert.branchOutput(U, T);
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

fn normalizeNamed(comptime paths: anytype) Paths {
    const names = @typeInfo(@TypeOf(paths)).@"struct".field_names;
    var children: [names.len]Pipe = undefined;
    inline for (names, 0..) |name, i| children[i] = utils.asPipe(@field(paths, name));
    const result = children;
    return .{ .items = &result, .names = names };
}
