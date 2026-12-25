const std = @import("std");
const assert = @import("../assert.zig");
const pipes = @import("../pipe.zig");
const Flow = pipes.Flow;

pub fn Route(In: type, comptime cases: []const pipes.Case) type {
    assert.exhaustive(In, cases[cases.len - 1].predicate == null);

    var types: [cases.len]type = undefined;
    var output: ?type = null;
    for (cases, 0..) |case, i| {
        if (case.predicate) |Test| assert.predicate(@TypeOf(Test.call(@as(In, undefined))));
        types[i] = case.path.Instance(In);
        const T = types[i].Output orelse continue;
        if (output) |U| assert.routeOutput(U, T);
        output = T;
    }
    const Out = output;
    const Children = @Tuple(&types);

    return struct {
        const Self = @This();
        pub const Output = Out;

        children: Children = std.mem.zeroInit(Children, .{}),
        inputs: [cases.len]Flow = @splat(.more),
        // Draining stops predicate evaluation but still lets pending values through.
        state: enum { open, draining, closed } = .open,

        pub fn push(self: *Self, item: In, down: anytype) Flow {
            if (self.state != .open) return .done;
            inline for (cases, 0..) |case, i| {
                const matches = if (case.predicate) |Test| Test.call(item) else true;
                if (matches) return self.matched(i, item, down);
            }
            return .more;
        }

        fn matched(self: *Self, comptime i: usize, item: In, down: anytype) Flow {
            // A stopped case still owns its matches.
            if (self.inputs[i] == .done) return .more;
            self.inputs[i] = self.children[i].push(item, self.join(down));
            if (self.state == .closed) return .done;
            if (self.inputs[i] == .more) return .more;
            for (self.inputs) |input| if (input == .more) return .more;
            self.state = .draining;
            return .done;
        }

        pub fn close(self: *Self, _: Flow, down: anytype) void {
            inline for (&self.children, self.inputs) |*child, input| {
                if (@TypeOf(down) == pipes.End or self.state == .closed)
                    child.close(.done, pipes.End{})
                else
                    child.close(input, self.join(down));
            }
        }

        fn join(self: *Self, down: anytype) Join(@TypeOf(down)) {
            return .{ .down = down, .route = self };
        }

        fn Join(Down: type) type {
            return struct {
                down: Down,
                route: *Self,

                pub fn push(self: @This(), item: anytype) Flow {
                    if (self.route.state == .closed) return .done;
                    const flow = self.down.push(item);
                    if (flow == .done) self.route.state = .closed;
                    return flow;
                }
            };
        }
    };
}
