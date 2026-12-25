const assert = @import("../assert.zig");
const Bound = @import("../di.zig").Bound;
const utils = @import("../utils.zig");
const pipes = @import("../pipe.zig");
const Pipe = pipes.Pipe;
const Flow = pipes.Flow;

pub const Case = struct {
    predicate: ?type,
    path: Pipe,
};

/// Match an item with a bool predicate and pass it unchanged to the path.
pub fn when(comptime predicate: anytype, comptime path: anytype) Case {
    return .{ .predicate = Bound(predicate, 1), .path = utils.asPipe(path) };
}

/// The optional final case receives items that matched no predicate.
pub fn otherwise(comptime path: anytype) Case {
    return .{ .predicate = null, .path = utils.asPipe(path) };
}

/// The first matching case owns the item, even after that case stops.
/// Unmatched items are dropped. Error items require an otherwise case.
/// Sinks consume their own items. All emitting cases share one output type.
pub fn route(comptime cases: anytype) Pipe {
    comptime assert.route(cases);

    const list: [cases.len]Case = cases;
    return .{ .route = &list };
}

pub fn Route(In: type, comptime cases: []const Case) type {
    assert.exhaustive(In, cases[cases.len - 1].predicate == null);

    var types: [cases.len]type = undefined;
    var tests: []const type = &.{};
    var output: ?type = null;
    for (cases, 0..) |case, i| {
        if (case.predicate) |Test| {
            assert.predicate(Test.Result(&.{In}));
            tests = tests ++ [_]type{Test};
        }
        types[i] = case.path.Instance(In);
        const T = types[i].Output orelse continue;
        if (output) |U| assert.routeOutput(U, T);
        output = T;
    }
    const Out = output;
    const Children = @Tuple(&types);
    const Predicates = @Tuple(tests);

    return struct {
        const Self = @This();
        pub const Output = Out;

        children: Children,
        predicates: Predicates,
        inputs: [cases.len]Flow = @splat(.more),
        // Draining stops predicate evaluation but still lets pending values through.
        state: enum { open, draining, closed } = .open,

        pub fn init(di: anytype) Self {
            return .{
                .children = utils.initChildren(Children, di),
                .predicates = di.bind(Predicates),
            };
        }

        pub fn push(self: *Self, item: In, down: anytype) Flow {
            if (self.state != .open) return .done;
            inline for (cases, 0..) |case, i| {
                const matches = case.predicate == null or self.predicates[i].call(.{item});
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
