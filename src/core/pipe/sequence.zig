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
        output_type = stage.Instance(inputs[i], Scope, void).Output;
    }
    const output = output_type;
    var types: [stages.len]type = undefined;
    for (0..stages.len) |offset| {
        const i = stages.len - 1 - offset;
        types[i] = stages[i].Instance(inputs[i], Scope, if (offset == 0) Out else types[i + 1]);
    }
    const Types = types;

    return struct {
        const Self = @This();
        pub const Output = output;
        first: Types[0],
        stopped: bool = false,

        fn at(self: *Self, comptime i: usize) *Types[i] {
            if (i == 0) return &self.first;
            return utils.out(Types[i], self.at(i - 1));
        }

        pub fn outPtr(self: *Self) *Out {
            return utils.out(Out, self.at(stages.len - 1));
        }

        pub fn init(scope: anytype, out: Out) !Self {
            var self = Self{ .first = undefined };
            // Initialize left to right. The following iteration fills each pending out.
            inline for (Types, 0..) |Stage, i| {
                self.at(i).* = Stage.init(scope, if (i == stages.len - 1) out else undefined) catch |err| {
                    inline for (0..i) |j| self.at(i - 1 - j).release();
                    return err;
                };
            }
            return self;
        }

        pub fn push(self: *Self, item: In) !Flow {
            if (self.stopped) return .done;
            const flow = try self.first.push(item);
            if (flow == .done) self.stopped = true;
            return flow;
        }

        pub fn flush(self: *Self, allow: bool) !void {
            inline for (0..stages.len) |i| try self.at(i).flush(Output == null or allow);
        }

        pub fn deinit(self: *Self) !void {
            defer self.release();
            try self.flush(true);
        }

        pub fn release(self: *Self) void {
            inline for (0..stages.len) |i| self.at(stages.len - 1 - i).release();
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
