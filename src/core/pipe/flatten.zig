const types = @import("../types.zig");
const pipes = @import("../pipe.zig");
const Operator = pipes.Operator;
const Pipe = pipes.Pipe;
const ReceiverOf = pipes.ReceiverOf;
const Flow = pipes.Flow;

pub fn flatten() Operator {
    return .flatten;
}

pub fn Flatten(In: type, Scope: type, Downstream: type) type {
    return Pipe(In, Scope, Downstream, struct {
        const Self = @This();
        pub const Out: ?type = types.Element(In);
        const Receiver = ReceiverOf(Out, Downstream);

        pub fn push(_: *Self, items: In, recv: Receiver) Flow {
            for (items) |item| {
                if (recv.push(item) == .done) return .done;
            }
            return .more;
        }
    });
}
