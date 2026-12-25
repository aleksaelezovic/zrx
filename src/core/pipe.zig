//! A pipe describes a program at comptime. Each run owns its mutable state.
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

    /// An open instance takes a downstream receiver on each push. Close it
    /// once with the last returned Flow, or .more if no items were pushed.
    pub fn Instance(comptime self: Pipe, In: type) type {
        return switch (self) {
            .transform => |H| transforms.Transform(In, H),
            .flatten => flattening.Flatten(In),
            .pipe => |children| sequences.Sequence(In, children),
            .branch => |paths| branches.Branch(In, paths),
            .route => |cases| routes.Route(In, cases),
        };
    }

    /// Drive a terminated pipe manually. Stop pushing on .done and call
    /// close() once, even after an early stop or with no input.
    pub fn asRoot(comptime self: Pipe, In: type) Root(In, self) {
        return .{};
    }

    /// Run a fresh instance of this pipe and flush its final values.
    pub fn run(comptime self: Pipe, input: anytype) void {
        const Source = @TypeOf(input);
        comptime assert.source(Source);

        var source = input;
        var root = self.asRoot(Source.Item);

        source.run(&root);
        root.close();
    }
};

fn Root(In: type, comptime p: Pipe) type {
    const Instance = p.Instance(In);
    assert.terminated(Instance.Output);

    return struct {
        instance: Instance = .{},

        pub fn push(self: *@This(), item: In) Flow {
            return self.instance.push(item, End{});
        }

        pub fn close(self: *@This()) void {
            self.instance.close(.done, End{});
        }
    };
}
