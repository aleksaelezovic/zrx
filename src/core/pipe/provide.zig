const di = @import("../di.zig");
const pipes = @import("../pipe.zig");
const Operator = pipes.Operator;
const sequence = @import("sequence.zig");

/// Supply dependencies for this pipe. Only the outermost provide also
/// supplies the source. Nested tuples share a scope. A nested provide can
/// shadow the parent's bindings for its child.
pub fn provide(comptime sub: anytype, comptime deps: anytype) Operator {
    return .{ .provide = Config(sub, deps) };
}

pub fn Config(comptime sub: anytype, comptime deps: anytype) type {
    return struct {
        pub const child = sequence.asOperator(sub);
        pub const bindings = @TypeOf(deps);
    };
}

pub fn Provide(In: type, P: type, Parent: type, Downstream: type, comptime index: ?usize) type {
    const Scope = di.Scope(if (index == null) void else Parent, P);
    const Child = pipes.InstanceOf(P.child, In, Scope, Downstream, 0);
    return struct {
        const Self = @This();
        pub const Out = Child.Out;
        inner: Child,

        pub fn init(parent: Parent.Ref, downstream: Downstream) Self {
            if (index == null and Parent != Scope)
                @compileError("provide needs its own acquired scope");
            const scope = if (index) |i| Parent.child(parent, i, P) else parent;
            return .{ .inner = .init(scope, downstream) };
        }

        pub fn push(self: *Self, item: In) pipes.Flow {
            return self.inner.push(item);
        }

        pub inline fn recv(self: *Self) *Downstream {
            return self.inner.recv();
        }

        pub fn deinit(self: *Self) void {
            self.inner.deinit();
        }
    };
}
