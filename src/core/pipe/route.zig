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

pub fn Route(In: type, comptime cases: []const Case, Scope: type, Out: type) type {
    assert.exhaustive(In, cases[cases.len - 1].predicate == null);

    var tests: []const type = &.{};
    for (cases) |case| {
        if (case.predicate) |Test| {
            assert.predicate(Test.Result(&.{In}));
            tests = tests ++ [_]type{Test};
        }
    }
    const Predicates = @Tuple(tests);

    return struct {
        const Self = @This();
        const children_types = blk: {
            var list: [cases.len]type = undefined;
            for (cases, 0..) |case, i| {
                const Receiver = if (case.path.Instance(In, Scope, void).Output == null) pipes.End else Join;
                list[i] = case.path.Instance(In, Scope, Receiver);
            }
            break :blk list;
        };
        const Children = @Tuple(&children_types);
        pub const Output = blk: {
            var output: ?type = null;
            for (children_types) |Child| {
                const T = Child.Output orelse continue;
                if (output) |U| assert.routeOutput(U, T);
                output = T;
            }
            break :blk output;
        };

        out: Out,
        children: Children,
        predicates: Predicates,
        inputs: [cases.len]Flow = @splat(.more),
        // Draining stops predicate evaluation but still lets pending values through.
        state: enum { open, draining, closed } = .open,

        pub fn init(scope: anytype, out: Out) !Self {
            return .{
                .out = out,
                .children = try utils.initChildren(Children, scope),
                .predicates = scope.bind(Predicates),
            };
        }

        pub fn release(self: *Self) void {
            utils.releaseChildren(&self.children, self.children.len);
        }

        pub fn push(self: *Self, item: In) !Flow {
            if (self.state != .open) return .done;
            inline for (cases, 0..) |case, i| {
                const matches = case.predicate == null or self.predicates[i].call(.{item});
                if (matches) return self.matched(i, item);
            }
            return .more;
        }

        fn matched(self: *Self, comptime i: usize, item: In) !Flow {
            // A stopped case still owns its matches.
            if (self.inputs[i] == .done) return .more;
            if (children_types[i].Output != null) utils.out(Join, &self.children[i]).* = .{ .route = self };
            self.inputs[i] = try self.children[i].push(item);
            if (self.state == .closed) return .done;
            if (self.inputs[i] == .more) return .more;
            for (self.inputs) |input| if (input == .more) return .more;
            self.state = .draining;
            return .done;
        }

        pub fn flush(self: *Self, allow: bool) !void {
            inline for (&self.children) |*child| {
                if (@TypeOf(child.*).Output != null) utils.out(Join, child).* = .{ .route = self };
                try child.flush(@TypeOf(child.*).Output == null or (allow and self.state != .closed));
            }
        }

        pub fn deinit(self: *Self) !void {
            defer self.release();
            try self.flush(true);
        }

        const Join = struct {
            route: *Self,

            pub fn push(self: @This(), item: anytype) !Flow {
                if (self.route.state == .closed) return .done;
                const flow = try self.route.out.push(item);
                if (flow == .done) self.route.state = .closed;
                return flow;
            }
        };
    };
}
