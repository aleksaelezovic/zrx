//! A pipe describes a program at comptime. Each run owns its mutable state.
const env = @import("di.zig");
const providers = @import("pipe/provide.zig");
const per_item = @import("pipe/using.zig");
const sources = @import("source.zig");
const assert = @import("assert.zig");
const transforms = @import("pipe/transform.zig");
const flattening = @import("pipe/flatten.zig");
const sequences = @import("pipe/sequence.zig");

pub const Emit = transforms.Emit;
pub const transform = transforms.transform;
pub const flatten = flattening.flatten;
pub const pipe = sequences.pipe;
pub const provide = providers.provide;
pub const using = per_item.using;

pub const Flow = enum { more, done };

/// No downstream receiver. A sink still flushes.
pub const End = struct {
    pub fn push(_: End, _: anytype) Flow {
        return .done;
    }
};

pub const Pipe = union(enum) {
    transform: type,
    flatten,
    pipe: []const Pipe,
    provide: type,
    using: type,

    /// The receiver is stored by value. Pass a pointer to share an external sink.
    /// Initialize with .init(&scope, out), then push until .done or exhaustion.
    /// Call deinit() once to flush and release. The caller owns out.
    pub fn Instance(comptime self: Pipe, In: type, Scope: type, Out: type) type {
        const P = Stage(self, In, Scope, Out);
        if (Out == End) assert.terminated(P.Output);
        return struct {
            const Self = @This();
            pub const Output = P.Output;
            pub const InitError = P.InitError;

            pipe: P,

            pub fn init(scope: anytype, out: Out) InitError!Self {
                return .{ .pipe = try P.init(scope, out) };
            }

            pub fn push(instance: *Self, item: In) Flow {
                return instance.pipe.push(item);
            }

            pub fn deinit(instance: *Self) void {
                _ = instance.pipe.deinit(.flush);
                _ = instance.pipe.deinit(.release);
            }
        };
    }

    /// Acquire before starting the source. A failed source skips final emissions.
    pub fn run(comptime self: Pipe, input: anytype, bindings: anytype) !void {
        const Source = @TypeOf(input);
        comptime assert.source(Source);
        var scope = try env.acquire({}, bindings);
        defer scope.release();

        const P = self.Instance(Source.Item, @TypeOf(scope), End);
        var instance: P = try .init(&scope, .{});
        sources.run(input, &scope, &instance) catch |err| {
            _ = instance.pipe.deinit(.release);
            return err;
        };
        instance.deinit();
    }
};

// Keep all scopes alive until the last pending value has been consumed.
pub const Phase = enum { flush, release };

pub fn Stage(comptime spec: Pipe, In: type, Scope: type, Out: type) type {
    return switch (spec) {
        .transform => |H| transforms.Transform(In, H, Out),
        .flatten => flattening.Flatten(In, Out),
        .pipe => |children| sequences.Sequence(In, children, Scope, Out),
        .provide => |S| providers.Provide(In, S, Scope, Out),
        .using => |S| per_item.Using(In, S, Scope, Out),
    };
}
