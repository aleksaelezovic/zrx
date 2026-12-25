//! A pipe describes a program at comptime. Each run owns its mutable state.
const assert = @import("assert.zig");
const transforms = @import("pipe/transform.zig");
const Transform = transforms.Transform;
const Flatten = @import("pipe/flatten.zig").Flatten;
const Sequence = @import("pipe/sequence.zig").Sequence;
const Branch = @import("pipe/branch.zig").Branch;
const Route = @import("pipe/route.zig").Route;

pub const Emit = transforms.Emit;

pub const Flow = enum { more, done };

/// No downstream receiver. A sink still flushes.
pub const End = struct {};

pub const Paths = struct {
    items: []const Pipe,
    names: ?[]const [:0]const u8 = null,
};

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
            .transform => |H| Transform(In, H),
            .flatten => Flatten(In),
            .pipe => |children| Sequence(In, children),
            .branch => |paths| Branch(In, paths),
            .route => |cases| Route(In, cases),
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

/// A handler applies each item and may flush one final result at close.
/// Returning .last or .end from apply suppresses a later flush.
pub fn transform(H: type) Pipe {
    comptime assert.transform(H);

    return .{ .transform = H };
}

pub fn flatten() Pipe {
    return .flatten;
}

pub fn pipe(comptime ops: anytype) Pipe {
    comptime assert.pipe(@TypeOf(ops));

    return .{ .pipe = normalize(ops) };
}

/// Visit open paths in order. In a tuple, sinks consume their own items and
/// the other paths emit one common type. A tuple of only sinks is terminal.
/// Named paths must all emit and produce a tagged union keyed by field name.
pub fn branch(comptime paths: anytype) Pipe {
    comptime assert.branch(@TypeOf(paths));

    if (@typeInfo(@TypeOf(paths)).@"struct".is_tuple)
        return .{ .branch = .{ .items = normalize(paths) } };
    return .{ .branch = normalizeNamed(paths) };
}

pub const Case = struct {
    predicate: ?type,
    path: Pipe,
};

/// Match an item with a bool predicate and pass it unchanged to the path.
pub fn when(comptime predicate: anytype, comptime path: anytype) Case {
    comptime _ = assert.handler(predicate, 1);

    const Test = struct {
        pub const call = predicate;
    };
    return .{ .predicate = Test, .path = asPipe(path) };
}

/// The optional final case receives items that matched no predicate.
pub fn otherwise(comptime path: anytype) Case {
    return .{ .predicate = null, .path = asPipe(path) };
}

/// The first matching case owns the item, even after that case stops.
/// Unmatched items are dropped. Error items require an otherwise case.
/// Sinks consume their own items. All emitting cases share one output type.
pub fn route(comptime cases: anytype) Pipe {
    comptime assert.route(cases);

    const list: [cases.len]Case = cases;
    return .{ .route = &list };
}

fn normalize(comptime ops: anytype) []const Pipe {
    var children: [ops.len]Pipe = undefined;
    inline for (ops, 0..) |op, i| children[i] = asPipe(op);
    const result = children;
    return &result;
}

fn normalizeNamed(comptime paths: anytype) Paths {
    const names = @typeInfo(@TypeOf(paths)).@"struct".field_names;
    var children: [names.len]Pipe = undefined;
    inline for (names, 0..) |name, i| children[i] = asPipe(@field(paths, name));
    const result = children;
    return .{ .items = &result, .names = names };
}

fn asPipe(comptime op: anytype) Pipe {
    return if (@TypeOf(op) == Pipe) op else pipe(op);
}
