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

pub fn Branch(In: type, comptime spec: Paths, Scope: type, Out: type) type {
    const paths = spec.items;
    return struct {
        const Self = @This();
        const types = blk: {
            var list: [paths.len]type = undefined;
            for (paths, 0..) |path, i| {
                const Receiver = if (path.Instance(In, Scope, void).Output == null) pipes.End else Join(i);
                list[i] = path.Instance(In, Scope, Receiver);
            }
            break :blk list;
        };
        const Children = @Tuple(&types);
        pub const Output: ?type = if (spec.names) |names| Tagged(names, &types) else commonOutput(&types);

        out: Out,
        children: Children,
        inputs: [paths.len]Flow = @splat(.more),
        out_done: bool = false,

        pub fn init(scope: anytype, out: Out) !Self {
            return .{ .out = out, .children = try utils.initChildren(Children, scope) };
        }

        pub fn release(self: *Self) void {
            utils.releaseChildren(&self.children, self.children.len);
        }

        pub fn push(self: *Self, item: In) !Flow {
            if (Output != null and self.out_done) return .done;
            var flow: Flow = .done;
            inline for (&self.children, &self.inputs, 0..) |*child, *input, i| {
                if (input.* == .more) {
                    if (@TypeOf(child.*).Output != null) utils.out(Join(i), child).* = .{ .branch = self };
                    input.* = try child.push(item);
                    if (Output != null and self.out_done) return .done;
                    if (input.* == .more) flow = .more;
                }
            }
            return flow;
        }

        pub fn flush(self: *Self, allow: bool) !void {
            inline for (&self.children, 0..) |*child, i| {
                if (@TypeOf(child.*).Output != null) utils.out(Join(i), child).* = .{ .branch = self };
                try child.flush(@TypeOf(child.*).Output == null or (allow and !self.out_done));
            }
        }

        pub fn deinit(self: *Self) !void {
            defer self.release();
            try self.flush(true);
        }

        fn Join(comptime i: usize) type {
            return struct {
                branch: *Self,

                pub fn push(self: @This(), item: anytype) !Flow {
                    if (self.branch.out_done) return .done;
                    const value = if (spec.names) |names| @unionInit(Output.?, names[i], item) else item;
                    const flow = try self.branch.out.push(value);
                    if (flow == .done) self.branch.out_done = true;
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
