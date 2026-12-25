const std = @import("std");
const assert = @import("../assert.zig");
const pipes = @import("../pipe.zig");
const Flow = pipes.Flow;

pub fn Branch(In: type, comptime spec: pipes.Paths) type {
    var types: [spec.items.len]type = undefined;
    for (spec.items, 0..) |path, i| types[i] = path.Instance(In);
    return Paths(In, &types, spec.names, null);
}

pub fn Route(In: type, comptime cases: []const pipes.Case) type {
    assert.exhaustive(In, cases[cases.len - 1].predicate == null);

    var types: [cases.len]type = undefined;
    for (cases, 0..) |case, i| {
        if (case.predicate) |Test| assert.predicate(@TypeOf(Test.call(@as(In, undefined))));
        types[i] = case.path.Instance(In);
    }
    return Paths(In, &types, null, cases);
}

fn Paths(
    In: type,
    types: []const type,
    comptime names: ?[]const [:0]const u8,
    comptime cases: ?[]const pipes.Case,
) type {
    const Out: ?type = if (names) |keys| Tagged(keys, types) else commonOutput(types, cases != null);
    const Children = @Tuple(types);
    const count = types.len;

    return struct {
        const Self = @This();
        pub const Output = Out;
        pub const push = if (cases == null) broadcast else select;

        children: Children = std.mem.zeroInit(Children, .{}),
        inputs: [count]Flow = @splat(.more),
        // Draining means every input stopped but pending values may still rejoin.
        state: enum { open, draining, closed } = .open,

        fn broadcast(self: *Self, item: In, down: anytype) Flow {
            if (self.state != .open) return .done;
            var flow: Flow = .done;
            inline for (0..count) |i| {
                if (self.inputs[i] == .more) {
                    self.send(i, item, down);
                    if (self.state == .closed) return .done;
                    if (self.inputs[i] == .more) flow = .more;
                }
            }
            if (flow == .done) self.state = .draining;
            return flow;
        }

        fn select(self: *Self, item: In, down: anytype) Flow {
            if (self.state != .open) return .done;
            inline for (cases.?, 0..) |case, i| {
                const matches = if (case.predicate) |Test| Test.call(item) else true;
                if (matches) return self.matched(i, item, down);
            }
            return .more;
        }

        fn matched(self: *Self, comptime i: usize, item: In, down: anytype) Flow {
            // A match belongs to this path even when only other paths are open.
            if (self.inputs[i] == .done) return .more;
            self.send(i, item, down);
            if (self.state == .closed) return .done;
            if (self.inputs[i] == .more) return .more;
            for (self.inputs) |input| if (input == .more) return .more;
            self.state = .draining;
            return .done;
        }

        fn send(self: *Self, comptime i: usize, item: In, down: anytype) void {
            self.inputs[i] = self.children[i].push(item, self.join(i, down));
        }

        pub fn close(self: *Self, _: Flow, down: anytype) void {
            inline for (&self.children, 0..) |*child, i| {
                if (@TypeOf(down) == pipes.End or self.state == .closed)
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
                    if (self.branch.state == .closed) return .done;
                    const value = if (names) |keys| @unionInit(Out.?, keys[i], item) else item;
                    const flow = self.down.push(value);
                    if (flow == .done) self.branch.state = .closed;
                    return flow;
                }
            };
        }
    };
}

fn commonOutput(comptime types: []const type, comptime routed: bool) ?type {
    var output: ?type = null;
    for (types) |Child| {
        const T = Child.Output orelse continue;
        if (output) |U| assert.sameOutput(U, T, routed);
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
