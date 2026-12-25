const di = @import("../di.zig");
const pipes = @import("../pipe.zig");
const utils = @import("../utils.zig");
const Pipe = pipes.Pipe;
const Flow = pipes.Flow;

/// Open one child scope for the lifetime of the pipe.
pub fn provide(comptime deps: anytype, comptime sub: anytype) Pipe {
    return .{ .provide = struct {
        pub const bindings = deps;
        pub const child = utils.asPipe(sub);
    } };
}

pub fn Provide(In: type, S: type, Parent: type, Out: type) type {
    const Local = di.Scope(Parent, @TypeOf(S.bindings));
    const Inner = pipes.Stage(S.child, In, Local, Out);
    return struct {
        const Self = @This();
        pub const Output = Inner.Output;
        pub const InitError = Local.AcquireError || Inner.InitError;

        scope: Local,
        inner: Inner,

        pub fn init(scope: *const Parent, out: Out) InitError!Self {
            var local = try di.acquire(scope.*, S.bindings);
            errdefer local.release();
            return .{ .scope = local, .inner = try .init(&local, out) };
        }

        pub fn push(self: *Self, item: In) Flow {
            return self.inner.push(item);
        }

        pub fn deinit(self: *Self, comptime phase: pipes.Phase) *Out {
            const out = self.inner.deinit(phase);
            if (phase == .release) self.scope.release();
            return out;
        }
    };
}
