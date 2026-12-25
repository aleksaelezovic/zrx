const assert = @import("../assert.zig");
const utils = @import("../utils.zig");
const pipes = @import("../pipe.zig");
const Pipe = pipes.Pipe;
const Flow = pipes.Flow;

pub fn pipe(comptime ops: anytype) Pipe {
    comptime assert.pipe(@TypeOf(ops));

    return .{ .pipe = utils.normalize(ops) };
}

pub fn Sequence(In: type, comptime children: []const Pipe, Scope: type, Out: type) type {
    const stages = flatten(children);

    // Infer inputs left to right, then store each following stage in out.
    var inputs: [stages.len]type = undefined;
    var output_type: ?type = In;
    for (stages, 0..) |stage, i| {
        inputs[i] = assert.input(output_type);
        output_type = pipes.Stage(stage, inputs[i], Scope, void).Output;
    }
    const output = output_type;
    var types: [stages.len]type = undefined;
    for (0..stages.len) |offset| {
        const i = stages.len - 1 - offset;
        types[i] = pipes.Stage(stages[i], inputs[i], Scope, if (offset == 0) Out else types[i + 1]);
    }
    const Types = types;

    return struct {
        const Self = @This();
        pub const Output = output;
        pub const InitError = blk: {
            var errors: type = error{};
            for (Types) |T| errors = errors || T.InitError;
            break :blk errors;
        };
        first: Types[0],
        stopped: bool = false,

        pub fn init(scope: anytype, out: Out) InitError!Self {
            return .{ .first = try build(0, scope, out) };
        }

        // Construct downstream first. Only the completed tail needs rollback.
        inline fn build(comptime i: usize, scope: anytype, out: Out) !Types[i] {
            if (i + 1 == stages.len) return Types[i].init(scope, out);
            var tail = try build(i + 1, scope, out);
            errdefer _ = unwind(i + 1, &tail, .release);
            return Types[i].init(scope, tail);
        }

        pub fn push(self: *Self, item: In) Flow {
            if (self.stopped) return .done;
            const flow = self.first.push(item);
            if (flow == .done) self.stopped = true;
            return flow;
        }

        pub fn deinit(self: *Self, comptime phase: pipes.Phase) *Out {
            return unwind(0, &self.first, phase);
        }

        // Each stage hands back its output. Stop before the caller's receiver.
        inline fn unwind(comptime i: usize, stage: *Types[i], comptime phase: pipes.Phase) *Out {
            const tail = stage.deinit(phase);
            if (i + 1 == stages.len) return tail;
            return unwind(i + 1, tail, phase);
        }
    };
}

fn flatten(children: []const Pipe) []const Pipe {
    var result: []const Pipe = &.{};
    var steps = children;
    while (steps.len != 0) {
        const child = steps[0];
        steps = steps[1..];
        if (child == .pipe) {
            steps = child.pipe ++ steps;
        } else {
            result = result ++ &[_]Pipe{child};
        }
    }
    return result;
}
