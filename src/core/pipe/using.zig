const di = @import("../di.zig");
const pipes = @import("../pipe.zig");
const utils = @import("../utils.zig");
const Pipe = pipes.Pipe;
const Flow = pipes.Flow;

/// A fresh child and its resources live for exactly one push.
/// Acquisition errors are items. A terminal child emits only those errors.
pub fn using(comptime deps: anytype, comptime sub: anytype) Pipe {
    return .{ .using = struct {
        pub const bindings = deps;
        pub const child = utils.asPipe(sub);
    } };
}

pub fn Using(In: type, S: type, Parent: type, Out: type) type {
    const Local = di.Scope(*const Parent, @TypeOf(S.bindings));
    return struct {
        const Self = @This();
        const Inner = S.child.Instance(In, Local, Receiver);
        const Errors = Local.AcquireError || Inner.InitError;
        const fallible = if (@typeInfo(Errors).error_set.error_names) |names| names.len > 0 else true;
        pub const Output = if (fallible) output(Errors, Inner.Output) else Inner.Output;
        pub const InitError = error{};

        parent: Parent,
        out: Out,
        done: bool = false,

        pub fn init(scope: *const Parent, out: Out) InitError!Self {
            return .{ .parent = scope.*, .out = out };
        }

        pub fn push(self: *Self, item: In) Flow {
            if (self.done) return .done;
            self.process(item) catch |err| {
                if (!fallible) unreachable;
                return self.send(err);
            };
            return if (self.done) .done else .more;
        }

        fn process(self: *Self, item: In) Errors!void {
            const parent: *const Parent = &self.parent;
            var scope = try di.acquire(parent, S.bindings);
            defer scope.release();
            var inner: Inner = try .init(&scope, .{ .owner = self });
            _ = inner.push(item);
            inner.deinit();
        }

        fn send(self: *Self, item: Output.?) Flow {
            if (self.done) return .done;
            const flow = self.out.push(item);
            self.done = flow == .done;
            return flow;
        }

        // A local stop ends this item. Only the output can stop the stream.
        const Receiver = struct {
            owner: *Self,
            pub fn push(self: @This(), item: anytype) Flow {
                return self.owner.send(item);
            }
        };

        pub fn deinit(self: *Self, comptime _: pipes.Phase) *Out {
            return &self.out;
        }
    };
}

// Merge errors with an existing error item so handlers only need one catch.
fn output(Errors: type, child: ?type) ?type {
    const Item = child orelse return Errors;
    return switch (@typeInfo(Item)) {
        .error_union => |e| (Errors || e.error_set)!e.payload,
        .error_set => Errors || Item,
        else => Errors!Item,
    };
}
