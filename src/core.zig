//! A pipe describes a program at comptime. Each run owns its mutable state.
const std = @import("std");
const check = @import("core/check.zig");

pub const Pipe = union(enum) {
    transform: type,
    flatten,
    pipe: []const Pipe,
};

pub fn pipe(comptime ops: anytype) Pipe {
    const info = @typeInfo(@TypeOf(ops));
    if (info != .@"struct" or !info.@"struct".is_tuple)
        @compileError("expected a pipe or a tuple of pipes, found " ++ @typeName(@TypeOf(ops)));
    if (ops.len == 0)
        @compileError("pipe expects a tuple of at least one pipe, found " ++ @typeName(@TypeOf(ops)));
    var children: [ops.len]Pipe = undefined;
    inline for (ops, 0..) |op, i| children[i] = if (@TypeOf(op) == Pipe) op else pipe(op);
    const result = children;
    return .{ .pipe = &result };
}

pub fn transform(H: type) Pipe {
    if (@typeInfo(H) != .@"struct" or !@hasDecl(H, "apply"))
        @compileError("transform requires a struct with an apply method");
    return .{ .transform = H };
}

pub fn flatten() Pipe {
    return .flatten;
}

pub fn Emit(T: type) type {
    return union(enum) {
        skip,
        one: T,
        last: T,
        end,

        pub const Item = T;
    };
}

pub const Flow = enum { more, done };

pub fn fromSlice(items: anytype) Slice(std.meta.Elem(@TypeOf(items))) {
    return .{ .items = items };
}

fn Slice(T: type) type {
    return struct {
        pub const Item = T;
        items: []const T,

        pub fn run(self: @This(), out: anytype) void {
            for (self.items) |item| {
                if (out.push(item) == .done) break;
            }
        }
    };
}

pub fn run(input: anytype, comptime p: Pipe) void {
    const Source = @TypeOf(input);
    if (!std.meta.hasFn(Source, "run") or !@hasDecl(Source, "Item"))
        @compileError("run expects a source first, such as fromSlice(items), found " ++ @typeName(Source));

    var source = input;
    var root: Sequence(Source.Item, p) = .init();
    source.run(&root);
    root.finish();
}

// Instantiate a single sequence for the whole path, including nested groups.
fn Sequence(In: type, comptime p: Pipe) type {
    const stages = stageTypes(In, p);
    const Stages = @Tuple(stages);
    return struct {
        const Self = @This();

        children: Stages,
        // Number of leading stages that no longer need finish().
        closed_stages: usize = 0,

        fn init() Self {
            var self: Self = .{ .children = undefined };
            inline for (stages, 0..) |_, i| self.children[i] = .{};
            return self;
        }

        pub fn push(self: *Self, item: In) Flow {
            if (self.closed_stages != 0) return .done;
            return self.apply(0, item);
        }

        fn apply(self: *Self, comptime i: usize, item: anytype) Flow {
            const flow = self.children[i].apply(item, Next(i + 1){ .path = self });
            if (flow == .done) self.closed_stages = @max(self.closed_stages, i + 1);
            return flow;
        }

        fn finish(self: *Self) void {
            inline for (stages, 0..) |S, i| {
                if (@hasDecl(S, "finish") and i >= self.closed_stages) {
                    self.children[i].finish(Next(i + 1){ .path = self });
                }
            }
            self.closed_stages = stages.len;
        }

        fn Next(comptime i: usize) type {
            return struct {
                path: *Self,

                fn push(next: @This(), item: anytype) Flow {
                    return next.path.apply(i, item);
                }
            };
        }
    };
}

fn Transform(In: type, H: type) type {
    const h: *H = undefined;
    const Out = output(@TypeOf(h.apply(@as(In, undefined))));
    if (@hasDecl(H, "finish")) {
        const final = output(@TypeOf(h.finish()));
        if (final != null and final != Out)
            @compileError("finish must emit the same item type as apply");
    }

    return struct {
        const Output = Out;
        handler: H = .{},

        fn apply(self: *@This(), item: In, down: anytype) Flow {
            return emit(self.handler.apply(item), down);
        }

        pub fn finish(self: *@This(), down: anytype) void {
            if (@hasDecl(H, "finish")) _ = emit(self.handler.finish(), down);
        }
    };
}

fn Flatten(In: type) type {
    return struct {
        const Output = check.element(In);

        fn apply(_: *@This(), items: In, down: anytype) Flow {
            for (items) |item| {
                if (down.push(item) == .done) return .done;
            }
            return .more;
        }
    };
}

fn emit(result: anytype, down: anytype) Flow {
    if (@TypeOf(result) == void) return .more;
    return switch (result) {
        .skip => .more,
        .one => |x| down.push(x),
        .last => |x| {
            _ = down.push(x);
            return .done;
        },
        .end => .done,
    };
}

fn stageTypes(In: type, p: Pipe) []const type {
    var types: []const type = &.{};
    var item: ?type = In;
    var steps: []const Pipe = &.{p};
    while (steps.len != 0) {
        const stage = steps[0];
        steps = steps[1..];
        const Input = item orelse @compileError("nothing can follow a sink");
        const S = switch (stage) {
            .pipe => |children| {
                steps = children ++ steps;
                continue;
            },
            .transform => |H| Transform(Input, H),
            .flatten => Flatten(Input),
        };
        types = types ++ &[_]type{S};
        item = S.Output;
    }
    if (item != null) @compileError("end the pipe with forEach");
    return types;
}

fn output(Result: type) ?type {
    if (Result == void) return null;
    if (@typeInfo(Result) != .@"union" or !@hasDecl(Result, "Item") or Result != Emit(Result.Item))
        @compileError("a transform must return Emit(T) or void");
    return Result.Item;
}
