const di = @import("../di.zig");
const pipes = @import("../pipe.zig");
const Pipe = pipes.Pipe;
const Config = @import("provide.zig").Config;
const Operator = pipes.Operator;
const ReceiverOf = pipes.ReceiverOf;
const Flow = pipes.Flow;

/// A fresh inner pipe and its resources live for exactly one push.
/// Acquisition errors are items. A terminal child emits only those errors.
/// Consume borrowed output during the push or copy it before this scope ends.
pub fn using(comptime deps: anytype, comptime sub: anytype) Operator {
    return .{ .using = Config(sub, deps) };
}

pub fn Using(In: type, P: type, ParentScope: type, Downstream: type) type {
    const Scope = di.Scope(ParentScope, P);
    return Pipe(In, Downstream, struct {
        const Self = @This();
        const Inner = pipes.InstanceOf(P.child, In, Scope, InnerReceiver, 0);
        const Errors = Scope.AcquireError;
        const fallible = if (@typeInfo(Errors).error_set.error_names) |names| names.len > 0 else true;
        pub const Out = if (fallible) output(Errors, Inner.Out) else Inner.Out;
        const Receiver = ReceiverOf(Out, Downstream);

        parent_scope: ParentScope.Ref,

        pub fn init(parent_scope: ParentScope.Ref) Self {
            return .{ .parent_scope = parent_scope };
        }

        pub fn push(self: *Self, item: In, recv: Receiver) Flow {
            const parent = self.parent_scope;
            var flow: Flow = .more;
            const inner_recv: InnerReceiver = .{ .flow = &flow, .recv = recv };
            var scope: Scope = .{};
            scope.acquire(parent) catch |err| {
                if (!fallible) unreachable;
                return recv.push(err);
            };
            defer scope.release(parent);
            const local = scope.ref(parent);
            var inner: Inner = .init(local, inner_recv);
            _ = inner.push(item);
            inner.deinit();
            return flow;
        }

        // A local stop ends this item. Only the output can stop the stream.
        const InnerReceiver = struct {
            flow: *Flow,
            recv: Receiver,

            pub fn push(self: InnerReceiver, item: Out.?) Flow {
                self.flow.* = self.recv.push(item);
                return self.flow.*;
            }
        };
    });
}

// Merge errors with an existing error item so handlers only need one catch.
fn output(Errors: type, inner_output: ?type) ?type {
    const Item = inner_output orelse return Errors;
    return switch (@typeInfo(Item)) {
        .error_union => |e| (Errors || e.error_set)!e.payload,
        .error_set => Errors || Item,
        else => Errors!Item,
    };
}
