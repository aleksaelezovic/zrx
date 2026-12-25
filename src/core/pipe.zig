//! A pipe describes a program at comptime. Each run owns its mutable state.
const assert = @import("assert.zig");

pub const Flow = enum { more, done };

pub const Pipe = union(enum) {
    transform: type,
    flatten,
    pipe: []const Pipe,

    pub fn Instance(comptime self: Pipe, In: type) type {
        return switch (self) {
            .transform => |H| Transform(In, H),
            .flatten => Flatten(In),
            .pipe => |children| Sequence(In, children),
        };
    }

    /// Drive a terminated pipe manually. Stop pushing on .done and call
    /// finish() once, even after an early stop or with no input.
    pub fn asRoot(comptime self: Pipe, In: type) Root(In, self) {
        return .{};
    }

    /// Run a fresh instance of this pipe and flush its final values.
    pub fn run(comptime self: Pipe, input: anytype) void {
        const Source = @TypeOf(input);
        comptime assert.source(Source);

        var source = input;
        var root = self.asRoot(Source.Item);

        source.run(&root);
        root.finish();
    }
};

fn Root(In: type, comptime p: Pipe) type {
    const Instance = p.Instance(In);
    assert.terminated(Instance.Output);

    return struct {
        // A terminated pipe has no downstream receiver.
        const End = struct {};

        instance: Instance = .{},

        pub fn push(self: *@This(), item: In) Flow {
            return self.instance.push(item, End{});
        }

        pub fn finish(self: *@This()) void {
            self.instance.finish(End{});
        }
    };
}

pub fn transform(H: type) Pipe {
    comptime assert.transform(H);

    return .{ .transform = H };
}

fn Transform(In: type, H: type) type {
    const h: *H = undefined;
    const Apply = @TypeOf(h.apply(@as(In, undefined)));
    const Finish = if (@hasDecl(H, "finish")) @TypeOf(h.finish()) else void;
    const Out = assert.output(Apply, Finish);

    return struct {
        pub const Output = Out;
        handler: H = .{},

        pub fn push(self: *@This(), item: In, down: anytype) Flow {
            return emit(self.handler.apply(item), down);
        }

        pub fn finish(self: *@This(), down: anytype) void {
            if (@hasDecl(H, "finish")) _ = emit(self.handler.finish(), down);
        }
    };
}

fn emit(result: anytype, down: anytype) Flow {
    if (@TypeOf(result) == void) return .more;
    return switch (result) {
        .skip => .more,
        .one => |x| down.push(x),
        .last => |x| {
            _ = down.push(x);
            return .done;
        },
        .end => .done,
    };
}

pub fn Emit(T: type) type {
    return union(enum) {
        skip,
        one: T,
        last: T,
        end,

        pub const Item = T;
    };
}

pub fn flatten() Pipe {
    return .flatten;
}

fn Flatten(In: type) type {
    return struct {
        pub const Output = assert.element(In);

        pub fn push(_: *@This(), items: In, down: anytype) Flow {
            for (items) |item| {
                if (down.push(item) == .done) return .done;
            }
            return .more;
        }

        pub fn finish(_: *@This(), _: anytype) void {}
    };
}

pub fn pipe(comptime ops: anytype) Pipe {
    comptime assert.pipe(@TypeOf(ops));

    var children: [ops.len]Pipe = undefined;
    inline for (ops, 0..) |op, i| children[i] = if (@TypeOf(op) == Pipe) op else pipe(op);
    const result = children;
    return .{ .pipe = &result };
}

fn Sequence(In: type, comptime children: []const Pipe) type {
    const stages = stageTypes(In, children);
    const Stages = @Tuple(stages);

    return struct {
        const Self = @This();
        pub const Output = stages[stages.len - 1].Output;

        children: Stages = initial,
        // Number of leading stages that no longer need finish().
        closed_stages: usize = 0,

        const initial = blk: {
            var values: Stages = undefined;
            for (stages, 0..) |_, i| values[i] = .{};
            break :blk values;
        };

        pub fn push(self: *Self, item: In, down: anytype) Flow {
            if (self.closed_stages != 0) return .done;
            return self.at(0, down).push(item);
        }

        pub fn finish(self: *Self, down: anytype) void {
            inline for (stages, 0..) |_, i| {
                if (i >= self.closed_stages)
                    self.children[i].finish(self.at(i + 1, down));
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
