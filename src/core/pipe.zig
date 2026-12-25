//! A pipe describes a program at comptime. Each run owns its mutable state.
const assert = @import("assert.zig");
const transforms = @import("pipe/transform.zig");
const Transform = transforms.Transform;
const Flatten = @import("pipe/flatten.zig").Flatten;
const Sequence = @import("pipe/sequence.zig").Sequence;
const Branch = @import("pipe/branch.zig").Branch;

pub const Emit = transforms.Emit;

pub const Flow = enum { more, done };

pub const Pipe = union(enum) {
    transform: type,
    flatten,
    pipe: []const Pipe,
    branch: []const Pipe,

    pub fn Instance(comptime self: Pipe, In: type) type {
        return switch (self) {
            .transform => |H| Transform(In, H),
            .flatten => Flatten(In),
            .pipe => |children| Sequence(In, children),
            .branch => |paths| Branch(In, paths),
        };
    }

    /// Drive a terminated pipe manually. Stop pushing on .done and call
    /// finish() once, even after an early stop or with no input.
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
        root.finish();
    }
};

fn Root(In: type, comptime p: Pipe) type {
    const Instance = p.Instance(In);
    assert.terminated(Instance.Output);

    return struct {
        // A terminated pipe has no downstream receiver.
        const End = struct {};

        instance: Instance = .{},

        pub fn push(self: *@This(), item: In) Flow {
            return self.instance.push(item, End{});
        }

        pub fn finish(self: *@This()) void {
            self.instance.finish(End{});
        }
    };
}

pub fn transform(H: type) Pipe {
    comptime assert.transform(H);

    return .{ .transform = H };
}

pub fn flatten() Pipe {
    return .flatten;
}

pub fn pipe(comptime ops: anytype) Pipe {
    return .{ .pipe = normalize("pipe", ops) };
}

/// Send each item to every open path in order. All paths must terminate.
pub fn branch(comptime paths: anytype) Pipe {
    return .{ .branch = normalize("branch", paths) };
}

fn normalize(comptime name: []const u8, comptime ops: anytype) []const Pipe {
    comptime assert.pipe(name, @TypeOf(ops));

    var children: [ops.len]Pipe = undefined;
    inline for (ops, 0..) |op, i| children[i] = if (@TypeOf(op) == Pipe) op else pipe(op);
    const result = children;
    return &result;
}
