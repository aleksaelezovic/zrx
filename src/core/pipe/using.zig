const di = @import("../di.zig");
const pipes = @import("../pipe.zig");
const pipe_provide = @import("provide.zig");
const Operator = pipes.Operator;
const Pipe = pipes.Pipe;
const ReceiverOf = pipes.ReceiverOf;
const Flow = pipes.Flow;

/// A fresh inner pipe and its resources live for exactly one push.
/// Acquisition errors are items. A terminal child emits only those errors.
pub fn using(comptime deps: anytype, comptime sub: anytype) Operator {
    return .{ .using = pipe_provide.Config(deps, sub) };
}

pub fn Using(In: type, Config: type, ParentScope: type, Downstream: type) type {
    const Scope = di.ChildScope(ParentScope, Config);
    return Pipe(In, ParentScope, Downstream, struct {
        const Self = @This();
        const Inner = Config.inner.Instance(In, Scope, InnerReceiver);
        const Errors = Scope.AcquireError;
        const fallible = if (@typeInfo(Errors).error_set.error_names) |names| names.len > 0 else true;
        pub const Out = if (fallible) output(Errors, Inner.Out) else Inner.Out;
        const Receiver = ReceiverOf(Out, Downstream);

        parent_scope: ParentScope.Ref,
        done: bool = false,

        pub fn init(parent_scope: ParentScope.Ref) Self {
            return .{ .parent_scope = parent_scope };
        }

        pub fn push(self: *Self, item: In, recv: Receiver) Flow {
            if (self.done) return .done;
            const parent = self.parent_scope;
            const inner_recv: InnerReceiver = .{ .done = &self.done, .recv = recv };
            var scope = Scope.init(Config.args);
            scope.acquireWith(parent) catch |err| {
                if (!fallible) unreachable;
                return inner_recv.push(err);
            };
            defer scope.releaseWith(parent);
            const local = scope.ref(parent);
            var inner = pipes.initInstance(Config.inner, Inner, local, inner_recv, 0);
            _ = inner.push(item);
            inner.deinit();
            return if (self.done) .done else .more;
        }

        // A local stop ends this item. Only the output can stop the stream.
        const InnerReceiver = struct {
            done: *bool,
            recv: Receiver,

            pub fn push(self: InnerReceiver, item: Out.?) Flow {
                if (self.done.*) return .done;
                const flow = self.recv.push(item);
                self.done.* = flow == .done;
                return flow;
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
