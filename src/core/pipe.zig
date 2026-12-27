//! Operators describe streams at comptime. A stream stores resources for its live input.
const assert = @import("assert.zig");
const di = @import("di.zig");
const sources = @import("source.zig");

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

/// Stop pushing on done. Always call deinit once, including after an early stop.
pub const Flow = enum { more, done };

pub const End = struct {
    pub fn push(_: End, _: anytype) Flow {
        return .done;
    }
};

/// Every operator is a comptime declaration, including the scoped operators.
pub const Operator = union(enum) {
    transform: type,
    flatten,
    sequence: []const Operator,
    provide: type,
    using: type,

    /// One stream holds resources for one live input at a time. Keep it in
    /// place until input.deinit() flushes the pipe and releases its resources.
    /// After deinit the same stream can be initialized again.
    pub fn Stream(comptime op: Operator, Item: type) type {
        const Scope = di.Root(op);
        return struct {
            pub const empty: @This() = .{};
            scope: Scope = .{},

            /// Acquire resources and build a fresh pipe. On failure all
            /// successful acquisitions have already been rolled back.
            pub fn init(self: *@This()) Scope.AcquireError!Input {
                try self.scope.acquire({});
                return .{
                    .scope = if (Scope.has_resources) &self.scope else {},
                    .instance = .init(&self.scope, .{}),
                };
            }

            // Keep the live pipe separate. Storing its borrowed pointers in
            // the same allocation as their targets blocks LLVM scalarization.
            const Input = struct {
                scope: if (Scope.has_resources) *Scope else void,
                instance: InstanceOf(op, Item, Scope, End, null),

                pub inline fn push(self: *@This(), item: Item) Flow {
                    return self.instance.push(item);
                }

                pub fn deinit(self: *@This()) void {
                    self.instance.deinit();
                    if (Scope.has_resources) self.scope.release({});
                }
            };

            // Borrow the live input without exposing its scope tree or teardown.
            const Context = *align(@alignOf(Input)) opaque {
                pub fn get(ctx: Context, T: type) T {
                    if (!Scope.has_resources) @compileError("missing dependency of type " ++ @typeName(T));
                    const input: *Input = @ptrCast(ctx);
                    return input.scope.get(T);
                }

                pub inline fn push(ctx: Context, item: Item) Flow {
                    const input: *Input = @ptrCast(ctx);
                    return input.push(item);
                }
            };
        };
    }
};

/// A source declares Item and run(self, ctx) void. It borrows ctx for the
/// duration of run, reads root bindings with ctx.get(T), and stops when
/// ctx.push(item) returns .done. Only acquisition can fail here.
/// Sources push processing errors as items. The stream owns teardown.
/// A handwritten main using process.init must install its context first.
pub fn run(comptime op: Operator, input: anytype) !void {
    const Source = @TypeOf(input);
    comptime assert.source(Source);
    const Stream = op.Stream(Source.Item);
    var stream: Stream = .empty;
    var recv = try stream.init();
    defer recv.deinit();
    const ctx: Stream.Context = @ptrCast(&recv);
    sources.invoke(input, ctx);
}

// Internal to the core. Each child has a position in its scope.
// The root has no index and must end in a sink when run with End.
pub fn InstanceOf(comptime op: Operator, In: type, Scope: type, Downstream: type, comptime index: ?usize) type {
    const T = switch (op) {
        .transform => |H| pipe_transform.Transform(In, H, Downstream),
        .flatten => pipe_flatten.Flatten(In, Downstream),
        .sequence => |stages| pipe_sequence.Sequence(In, stages, Scope, Downstream),
        .provide => |P| pipe_provide.Provide(In, P, Scope, Downstream, index),
        .using => |P| pipe_using.Using(In, P, Scope, Downstream),
    };
    if (index == null and Downstream == End) assert.terminated(T.Out);
    return T;
}

/// State declares Out and push. Without init its fields use their defaults.
/// Optional flush may emit final items before optional deinit cleans up state.
pub fn Pipe(In: type, Downstream: type, State: type) type {
    return struct {
        const Self = @This();
        pub const Out = State.Out;

        state: State,
        downstream: Downstream,

        pub fn init(scope: anytype, downstream: Downstream) Self {
            return .{
                .state = if (@hasDecl(State, "init")) State.init(scope) else .{},
                .downstream = downstream,
            };
        }

        pub inline fn recv(self: *Self) *Downstream {
            return &self.downstream;
        }

        pub inline fn push(self: *Self, item: In) Flow {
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
