const assert = @import("../assert.zig");
const types = @import("../types.zig");
const pipe_provide = @import("provide.zig");
const pipes = @import("../pipe.zig");
const Operator = pipes.Operator;
const Flow = pipes.Flow;

pub fn sequence(comptime ops: anytype) Operator {
    comptime assert.sequence(@TypeOf(ops));

    return .{ .sequence = normalize(ops) };
}

fn normalize(comptime ops: anytype) []const Operator {
    var stages: []const Operator = &.{};
    inline for (ops) |op| {
        const stage = asOperator(op);
        stages = stages ++ if (stage == .sequence) stage.sequence else &[_]Operator{stage};
    }
    return stages;
}

pub fn asOperator(comptime op: anytype) Operator {
    if (pipe_provide.isProvided(@TypeOf(op))) return .{ .provide = pipe_provide.Config(op.args, @TypeOf(op).inner) };
    return if (@TypeOf(op) == Operator) op else sequence(op);
}

pub fn Sequence(In: type, comptime stages: []const Operator, Scope: type, Downstream: type) type {
    const Types = resolve(In, stages, Scope, Downstream);

    return struct {
        const Self = @This();
        pub const Out = Types[stages.len - 1].Out;
        first: Types[0],
        stopped: bool = false,

        pub fn init(scope: Scope.Ref, downstream: Downstream) Self {
            return .{ .first = build(0, scope, downstream) };
        }

        pub fn push(self: *Self, item: In) Flow {
            if (self.stopped) return .done;
            const flow = self.first.push(item);
            if (flow == .done) self.stopped = true;
            return flow;
        }

        pub inline fn recv(self: *Self) *Downstream {
            return walk(0, &self.first, null);
        }

        pub fn deinit(self: *Self) void {
            _ = walk(0, &self.first, deinitChild);
        }

        inline fn build(comptime i: usize, scope: Scope.Ref, downstream: Downstream) Types[i] {
            const next = if (i + 1 == stages.len) downstream else build(i + 1, scope, downstream);
            return pipes.initInstance(stages[i], Types[i], scope, next, i);
        }

        // Follow the live chain in stream order. The caller owns the final receiver.
        inline fn walk(comptime i: usize, child: *Types[i], comptime visit: ?fn (anytype) void) *Downstream {
            const next = child.recv();
            if (visit) |f| f(child);
            if (i + 1 == stages.len) return next;
            return walk(i + 1, next, visit);
        }

        fn deinitChild(child: anytype) void {
            child.deinit();
        }
    };
}

// Infer inputs left to right, then connect the types from the last stage back.
fn resolve(In: type, comptime stages: []const Operator, Scope: type, Downstream: type) [stages.len]type {
    var inputs: [stages.len]type = undefined;
    inputs[0] = In;
    for (1..stages.len) |i| {
        const Previous = stages[i - 1].Instance(inputs[i - 1], Scope, void);
        inputs[i] = types.Input(Previous.Out);
    }

    var instances: [stages.len]type = undefined;
    var next = Downstream;
    var i = stages.len;
    while (i > 0) {
        i -= 1;
        next = stages[i].Instance(inputs[i], Scope, next);
        instances[i] = next;
    }
    return instances;
}
