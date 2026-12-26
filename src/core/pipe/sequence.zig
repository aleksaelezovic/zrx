const assert = @import("../assert.zig");
const types = @import("../types.zig");
const pipes = @import("../pipe.zig");
const Operator = pipes.Operator;
const Flow = pipes.Flow;

pub fn sequence(comptime ops: anytype) Operator {
    @setEvalBranchQuota(types.branch_quota);
    assert.sequence(@TypeOf(ops));
    var stages: []const Operator = &.{};
    inline for (ops) |value| {
        const stage = asOperator(value);
        stages = stages ++ if (stage == .sequence) stage.sequence else &[_]Operator{stage};
    }
    return .{ .sequence = stages };
}

pub fn asOperator(comptime op: anytype) Operator {
    return if (@TypeOf(op) == Operator) op else sequence(op);
}

pub fn Sequence(In: type, comptime stages: []const Operator, Scope: type, Downstream: type) type {
    return struct {
        const Self = @This();
        const Types = resolveStages(In, stages, Scope, Downstream);
        pub const Out = Types[stages.len - 1].Out;
        first: Types[0],

        pub fn init(scope: Scope.Ref, downstream: Downstream) Self {
            return .{ .first = build(0, scope, downstream) };
        }

        pub inline fn push(self: *Self, item: In) Flow {
            return self.first.push(item);
        }

        pub inline fn recv(self: *Self) *Downstream {
            return walk(0, &self.first, null);
        }

        pub fn deinit(self: *Self) void {
            _ = walk(0, &self.first, deinitChild);
        }

        inline fn build(comptime i: usize, scope: Scope.Ref, downstream: Downstream) Types[i] {
            const next = if (i + 1 == stages.len) downstream else build(i + 1, scope, downstream);
            return Types[i].init(scope, next);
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
fn resolveStages(In: type, comptime stages: []const Operator, Scope: type, Downstream: type) [stages.len]type {
    @setEvalBranchQuota(types.branch_quota);
    var inputs: [stages.len]type = undefined;
    inputs[0] = In;
    for (1..stages.len) |i| {
        const Previous = pipes.InstanceOf(stages[i - 1], inputs[i - 1], Scope, void, i - 1);
        inputs[i] = types.Input(Previous.Out);
    }

    var instances: [stages.len]type = undefined;
    var next = Downstream;
    var i = stages.len;
    while (i > 0) {
        i -= 1;
        next = pipes.InstanceOf(stages[i], inputs[i], Scope, next, i);
        instances[i] = next;
    }
    return instances;
}
