//! A pipe describes a program at comptime. Each run owns its mutable state.
const assert = @import("assert.zig");
const transforms = @import("pipe/transform.zig");
const Transform = transforms.Transform;
const Flatten = @import("pipe/flatten.zig").Flatten;
const Sequence = @import("pipe/sequence.zig").Sequence;
const Branch = @import("pipe/branch.zig").Branch;

pub const Emit = transforms.Emit;

pub const Flow = enum { more, done };

pub const Paths = struct {
    items: []const Pipe,
    names: ?[]const [:0]const u8,
};

pub const Pipe = union(enum) {
    transform: type,
    flatten,
    pipe: []const Pipe,
    branch: Paths,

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
    return .{ .pipe = normalize(.pipe, ops).items };
}

/// Visit open paths in order. In a tuple, sinks consume their own items and
/// the other paths emit one common type. A tuple of only sinks is terminal.
/// Named paths must all emit and produce a tagged union keyed by field name.
pub fn branch(comptime paths: anytype) Pipe {
    return .{ .branch = normalize(.branch, paths) };
}

fn normalize(comptime kind: enum { pipe, branch }, comptime ops: anytype) Paths {
    comptime assert.paths(kind, @TypeOf(ops));

    const fields = @typeInfo(@TypeOf(ops)).@"struct";
    var children: [fields.field_names.len]Pipe = undefined;
    inline for (fields.field_names, 0..) |name, i| {
        const op = @field(ops, name);
        children[i] = if (@TypeOf(op) == Pipe) op else pipe(op);
    }
    const result = children;
    return .{ .items = &result, .names = if (fields.is_tuple) null else fields.field_names };
}

pub fn finishOnStop(Child: type) bool {
    return Child.Output == null or @hasDecl(Child, "finishSinks");
}

// Once the shared output closes, only independent sinks can still consume.
pub fn finishSinks(child: anytype) void {
    const Child = @TypeOf(child.*);
    if (Child.Output == null) {
        child.finish(.{});
    } else if (@hasDecl(Child, "finishSinks")) {
        child.finishSinks();
    }
}
