//! A pipe describes a program at comptime. Each run owns its mutable state.
const DI = @import("di.zig").DI;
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
pub const Paths = branches.Paths;
pub const branch = branches.branch;
pub const Case = routes.Case;
pub const when = routes.when;
pub const otherwise = routes.otherwise;
pub const route = routes.route;

pub const Flow = enum { more, done };

/// No downstream receiver. A sink still flushes.
pub const End = struct {};

pub const Pipe = union(enum) {
    transform: type,
    flatten,
    pipe: []const Pipe,
    branch: Paths,
    route: []const Case,

    /// Initialize an open instance with .init(&di). Pass a downstream receiver
    /// to each push and close once with the last Flow, or .more for no input.
    pub fn Instance(comptime self: Pipe, In: type) type {
        return switch (self) {
            .transform => |H| transforms.Transform(In, H),
            .flatten => flattening.Flatten(In),
            .pipe => |children| sequences.Sequence(In, children),
            .branch => |paths| branches.Branch(In, paths),
            .route => |cases| routes.Route(In, cases),
        };
    }

    /// Drive a terminated pipe manually using acquired dependencies. Stop
    /// pushing on .done and close once before releasing the dependencies.
    pub fn asRoot(comptime self: Pipe, In: type, di: anytype) Root(In, self) {
        return .{ .instance = .init(di) };
    }

    /// Acquire dependencies before starting the source and release them after close.
    pub fn run(comptime self: Pipe, input: anytype, deps: anytype) !void {
        const Source = @TypeOf(input);
        comptime assert.source(Source);

        var di: DI(@TypeOf(deps)) = .init(deps);
        try di.acquire();
        defer di.release();

        var root = self.asRoot(Source.Item, &di);
        sources.run(input, &di, &root);
        root.close();
    }
};

fn Root(In: type, comptime p: Pipe) type {
    const Instance = p.Instance(In);
    assert.terminated(Instance.Output);

    return struct {
        instance: Instance,

        pub fn push(self: *@This(), item: In) Flow {
            return self.instance.push(item, End{});
        }

        pub fn close(self: *@This()) void {
            self.instance.close(.done, End{});
        }
    };
}
