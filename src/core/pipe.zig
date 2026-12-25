//! A pipe describes a program at comptime. Each run owns its mutable state.
const env = @import("di.zig");
const scopes = @import("pipe/scope.zig");
const sources = @import("source.zig");
const assert = @import("assert.zig");
const transforms = @import("pipe/transform.zig");
const flattening = @import("pipe/flatten.zig");
const sequences = @import("pipe/sequence.zig");

pub const Emit = transforms.Emit;
pub const transform = transforms.transform;
pub const flatten = flattening.flatten;
pub const pipe = sequences.pipe;
pub const provide = scopes.provide;
pub const using = scopes.using;

pub const Flow = enum { more, done };

/// No downstream receiver. A sink still flushes.
pub const End = struct {
    pub fn push(_: End, _: anytype) !Flow {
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
    /// Call deinit() once to flush and release. On a failed push, call release()
    /// instead to discard partial output. Neither call finalizes a supplied receiver.
    pub fn Instance(comptime self: Pipe, In: type, Scope: type, Out: type) type {
        const P = switch (self) {
            .transform => |H| transforms.Transform(In, H, Out),
            .flatten => flattening.Flatten(In, Out),
            .pipe => |children| sequences.Sequence(In, children, Scope, Out),
            .provide => |S| scopes.Provide(In, S, Scope, Out),
            .using => |S| scopes.Using(In, S, Scope, Out),
        };
        if (Out == End) assert.terminated(P.Output);
        return P;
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
            instance.release();
            return err;
        };
        try instance.deinit();
    }
};
