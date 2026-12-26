//! Operators describe the pipeline at comptime. Each run owns its mutable state.
const assert = @import("assert.zig");
const di = @import("di.zig");

const pipe_transform = @import("pipe/transform.zig");
const pipe_flatten = @import("pipe/flatten.zig");
const pipe_sequence = @import("pipe/sequence.zig");
const pipe_provide = @import("pipe/provide.zig");
const pipe_using = @import("pipe/using.zig");

pub const Emit = pipe_transform.Emit;
pub const transform = pipe_transform.transform;
pub const flatten = pipe_flatten.flatten;
pub const sequence = pipe_sequence.sequence;
pub const provide = pipe_provide.provide;
pub const using = pipe_using.using;

const Transform = pipe_transform.Transform;
const Flatten = pipe_flatten.Flatten;
const Sequence = pipe_sequence.Sequence;
const Using = pipe_using.Using;

pub const Flow = enum { more, done };

pub const End = struct {
    const Self = @This();

    pub fn push(_: Self, _: anytype) Flow {
        return .done;
    }
};

/// A compile-time description. The public API calls this type z.Pipe.
pub const Operator = union(enum) {
    transform: type,
    flatten,
    sequence: []const Operator,
    provide: type,
    using: type,

    const Self = @This();

    /// A sequence finalizes its own stages. A supplied output stays caller-owned.
    pub fn Instance(comptime self: Self, In: type, ScopeType: type, Downstream: type) type {
        const Scope = if (ScopeType == void) @TypeOf(di.empty) else ScopeType;
        const P = switch (self) {
            .transform => |H| Transform(In, H, Scope, Downstream),
            .flatten => Flatten(In, Scope, Downstream),
            .sequence => |children| Sequence(In, children, Scope, Downstream),
            .provide => |Config| return Config.inner.Instance(In, di.ChildScope(Scope, Config), Downstream),
            .using => |Config| Using(In, Config, Scope, Downstream),
        };
        if (Downstream == End) assert.terminated(P.Out);
        return P;
    }

    /// Keep the acquired scope at this address through deinit. A using
    /// borrows it to initialize a fresh scope for each item.
    pub fn init(comptime self: Self, In: type, scope: anytype, recv: anytype) self.Instance(In, @TypeOf(scope.*), @TypeOf(recv)) {
        const P = self.Instance(In, @TypeOf(scope.*), @TypeOf(recv));
        return initInstance(self, P, scope, recv, 0);
    }
};

// A provided pipe has exactly the state of its inner stage.
pub inline fn initInstance(comptime spec: Operator, Instance: type, scope: anytype, recv: anytype, comptime i: usize) Instance {
    if (spec != .provide) return .init(scope, recv);
    const Config = spec.provide;
    const Scope = if (@typeInfo(@TypeOf(scope)) == .pointer) @TypeOf(scope.*) else @TypeOf(scope.local.*);
    return initInstance(Config.inner, Instance, Scope.child(scope, i, Config), recv, 0);
}

/// State declares Out and push. Without init its fields use their defaults.
/// Optional flush may emit final items before optional deinit cleans up state.
pub fn Pipe(In: type, Scope: type, Downstream: type, State: type) type {
    return struct {
        const Self = @This();
        pub const Out = State.Out;

        state: State,
        downstream: Downstream,

        pub fn init(scope: Scope.Ref, downstream: Downstream) Self {
            return .{
                .state = if (@hasDecl(State, "init")) State.init(scope) else .{},
                .downstream = downstream,
            };
        }

        pub inline fn recv(self: *Self) *Downstream {
            return &self.downstream;
        }

        pub fn push(self: *Self, item: In) Flow {
            return self.state.push(item, self.borrowReceiver());
        }

        pub fn deinit(self: *Self) void {
            if (@hasDecl(State, "flush")) self.state.flush(self.borrowReceiver());
            if (@hasDecl(State, "deinit")) self.state.deinit();
        }

        inline fn borrowReceiver(self: *Self) ReceiverOf(Out, Downstream) {
            return @ptrCast(&self.downstream);
        }
    };
}

/// Borrowed for one push or flush. Only the downstream push is exposed.
pub fn ReceiverOf(comptime Out: ?type, Downstream: type) type {
    return *align(@alignOf(Downstream)) opaque {
        const Self = @This();

        pub inline fn push(self: *align(@alignOf(Downstream)) Self, item: Out.?) Flow {
            const downstream: *Downstream = @ptrCast(self);
            return downstream.*.push(item);
        }
    };
}
