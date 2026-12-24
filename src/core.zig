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
                if (out.process(item) == .done) break;
            }
        }
    };
}

pub fn run(source: anytype, comptime p: Pipe) void {
    var r: Run(@TypeOf(source), p) = .init(source);
    r.start();
}

fn Run(Source: type, comptime p: Pipe) type {
    if (!std.meta.hasFn(Source, "run") or !@hasDecl(Source, "Item"))
        @compileError("run expects a source first, such as fromSlice(items), found " ++ @typeName(Source));
    const State = stateType(p, Source.Item);

    return struct {
        const Self = @This();

        source: Source,
        state: State,

        // Number of leading stages that no longer need finish().
        // Nested pipes group stages without taking a slot themselves.
        closed_stages: usize = 0,

        fn init(source: Source) Self {
            var self: Self = .{ .source = source, .state = undefined };
            inline for (comptime std.meta.fieldTypes(State), 0..) |H, i| {
                if (H != void) self.state[i] = .{};
            }
            return self;
        }

        fn start(self: *Self) void {
            self.source.run(self);
            self.finish(&.{p}, 0);
            self.closed_stages = self.state.len;
        }

        pub fn process(self: *Self, item: Source.Item) Flow {
            if (self.closed_stages != 0) return .done;
            self.propagate(&.{p}, 0, item);
            return if (self.closed_stages == 0) .more else .done;
        }

        fn propagate(self: *Self, comptime steps: []const Pipe, comptime i: usize, item: anytype) void {
            const tail = steps[1..];
            switch (steps[0]) {
                .pipe => |children| self.propagate(children ++ tail, i, item),
                .transform => self.emit(tail, i + 1, self.state[i].apply(item)),
                .flatten => for (item) |x| {
                    self.propagate(tail, i + 1, x);
                    if (self.closed_stages > i + 1) break;
                },
            }
        }

        // A final value can stop a later stage. Recheck the counter at each step.
        fn finish(self: *Self, comptime steps: []const Pipe, comptime i: usize) void {
            if (steps.len == 0) return;
            const tail = steps[1..];
            switch (steps[0]) {
                .pipe => |children| return self.finish(children ++ tail, i),
                .transform => |H| if (@hasDecl(H, "finish") and i >= self.closed_stages) {
                    self.emit(tail, i + 1, self.state[i].finish());
                },
                .flatten => {},
            }
            self.finish(tail, i + 1);
        }

        fn emit(self: *Self, comptime tail: []const Pipe, comptime next: usize, result: anytype) void {
            if (@TypeOf(result) == void) return;
            switch (result) {
                .skip => {},
                .one => |x| self.propagate(tail, next, x),
                .last => |x| {
                    self.closed_stages = next;
                    self.propagate(tail, next, x);
                },
                .end => self.closed_stages = next,
            }
        }
    };
}

// Check the chain in execution order and allocate one state slot per leaf.
fn stateType(p: Pipe, Input: type) type {
    var fields: []const type = &.{};
    var item: ?type = Input;
    var steps: []const Pipe = &.{p};
    while (steps.len != 0) {
        const stage = steps[0];
        steps = steps[1..];
        switch (stage) {
            .pipe => |children| steps = children ++ steps,
            .flatten => {
                const In = item orelse @compileError("nothing can follow a sink");
                fields = fields ++ &[_]type{void};
                item = check.element(In);
            },
            .transform => |H| {
                const In = item orelse @compileError("nothing can follow a sink");
                fields = fields ++ &[_]type{H};
                const h: *H = undefined;
                item = output(@TypeOf(h.apply(@as(In, undefined))));
                if (@hasDecl(H, "finish")) {
                    const final = output(@TypeOf(h.finish()));
                    if (final != null and final != item)
                        @compileError("finish must emit the same item type as apply");
                }
            },
        }
    }
    if (item != null) @compileError("end the pipe with forEach");
    return @Tuple(fields);
}

fn output(Result: type) ?type {
    if (Result == void) return null;
    if (@typeInfo(Result) != .@"union" or !@hasDecl(Result, "Item") or Result != Emit(Result.Item))
        @compileError("a transform must return Emit(T) or void");
    return Result.Item;
}
