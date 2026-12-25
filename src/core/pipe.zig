//! A pipe describes a program at comptime. Each run owns its mutable state.
const env = @import("di.zig");
const scopes = @import("pipe/scope.zig");
const sources = @import("source.zig");
const assert = @import("assert.zig");
const transforms = @import("pipe/transform.zig");
const flattening = @import("pipe/flatten.zig");
const sequences = @import("pipe/sequence.zig");
const branches = @import("pipe/branch.zig");
const routes = @import("pipe/route.zig");

pub const Emit = transforms.Emit;
pub const transform = transforms.transform;
pub const flatten = flattening.flatten;
pub const pipe = sequences.pipe;
pub const provide = scopes.provide;
pub const using = scopes.using;
pub const Paths = branches.Paths;
pub const branch = branches.branch;
pub const Case = routes.Case;
pub const when = routes.when;
pub const otherwise = routes.otherwise;
pub const route = routes.route;

pub const Flow = enum { more, done };

/// No downstream receiver. A sink still flushes.
pub const End = struct {
    pub fn push(_: End, _: anytype) !Flow {
        return .done;
    }
};

pub const Pipe = union(enum) {
    transform: type,
    scoped: type,
    flatten,
    pipe: []const Pipe,
    branch: Paths,
    route: []const Case,

    /// The receiver is stored by value. Pass a pointer to share an external sink.
    /// Initialize with .init(&scope, out), then push until .done or exhaustion.
    /// Call deinit() once to flush and release. On a failed push, call release()
    /// instead to discard partial output. Neither call finalizes a supplied receiver.
    pub fn Instance(comptime self: Pipe, In: type, Scope: type, Out: type) type {
        const P = switch (self) {
            .transform => |H| transforms.Transform(In, H, Out),
            .flatten => flattening.Flatten(In, Out),
            .pipe => |children| sequences.Sequence(In, children, Scope, Out),
            .branch => |paths| branches.Branch(In, paths, Scope, Out),
            .route => |cases| routes.Route(In, cases, Scope, Out),
            .scoped => |S| S.Instance(In, Scope, Out),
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
