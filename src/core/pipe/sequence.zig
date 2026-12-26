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
    // Infer inputs left to right, then build the types from the last stage back.
    var inputs: [stages.len]type = undefined;
    var output_type: ?type = In;
    for (stages, 0..) |stage, i| {
        inputs[i] = types.Input(output_type);
        output_type = stage.Instance(inputs[i], Scope, void).Out;
    }
    const output = output_type;
    var instances: [stages.len]type = undefined;
    for (0..stages.len) |offset| {
        const i = stages.len - 1 - offset;
        const StageDownstream = if (offset == 0) Downstream else instances[i + 1];
        instances[i] = stages[i].Instance(inputs[i], Scope, StageDownstream);
    }
    const Types = instances;

    return struct {
        const Self = @This();
        pub const Out = output;
        first: Types[0],
        stopped: bool = false,

        pub fn init(scope: Scope.Ref, downstream: Downstream) Self {
            return .{ .first = build(0, scope, downstream) };
        }

        inline fn build(comptime i: usize, scope: Scope.Ref, downstream: Downstream) Types[i] {
            const next = if (i + 1 == stages.len) downstream else build(i + 1, scope, downstream);
            return pipes.initInstance(stages[i], Types[i], scope, next, i);
        }

        pub fn push(self: *Self, item: In) Flow {
            if (self.stopped) return .done;
            const flow = self.first.push(item);
            if (flow == .done) self.stopped = true;
            return flow;
        }

        // The last child stores the receiver. Find it at its current address.
        pub inline fn recv(self: *Self) *Downstream {
            return lastReceiver(0, &self.first);
        }

        inline fn lastReceiver(comptime i: usize, child: *Types[i]) *Downstream {
            const next = child.recv();
            if (i + 1 == stages.len) return next;
            return lastReceiver(i + 1, next);
        }

        pub fn deinit(self: *Self) void {
            deinitFrom(0, &self.first);
        }

        inline fn deinitFrom(comptime i: usize, child: *Types[i]) void {
            if (i + 1 == stages.len) return child.deinit();
            const next = child.recv();
            child.deinit();
            deinitFrom(i + 1, next);
        }
    };
}
