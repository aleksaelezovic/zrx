const di = @import("../di.zig");
const pipes = @import("../pipe.zig");
const utils = @import("../utils.zig");
const Flow = pipes.Flow;

/// Open one child scope for the lifetime of the pipe.
pub fn provide(comptime bindings: anytype, comptime sub: anytype) pipes.Pipe {
    const child = utils.asPipe(sub);
    return .{ .scoped = struct {
        pub fn Instance(In: type, Parent: type, Out: type) type {
            const Local = di.Scope(Parent, @TypeOf(bindings));
            const Inner = child.Instance(In, Local, Out);
            return struct {
                const Self = @This();
                pub const Output = Inner.Output;

                scope: Local,
                inner: Inner,

                pub fn outPtr(self: *Self) *Out {
                    return utils.out(Out, &self.inner);
                }

                pub fn init(scope: *const Parent, out: Out) !Self {
                    var local = try di.acquire(scope.*, bindings);
                    errdefer local.release();
                    return .{ .scope = local, .inner = try .init(&local, out) };
                }

                pub fn push(self: *Self, item: In) !Flow {
                    return self.inner.push(item);
                }

                pub fn flush(self: *Self, allow: bool) !void {
                    try self.inner.flush(allow);
                }

                pub fn deinit(self: *Self) !void {
                    defer self.release();
                    try self.flush(true);
                }

                pub fn release(self: *Self) void {
                    self.inner.release();
                    self.scope.release();
                }
            };
        }
    } };
}

/// A fresh child and its resources live for exactly one push.
pub fn using(comptime bindings: anytype, comptime sub: anytype) pipes.Pipe {
    const child = utils.asPipe(sub);
    return .{
        .scoped = struct {
            pub fn Instance(In: type, Parent: type, Out: type) type {
                const Local = di.Scope(*const Parent, @TypeOf(bindings));
                return struct {
                    const Self = @This();
                    const Inner = child.Instance(In, Local, Receiver);
                    pub const Output = Inner.Output;

                    parent: Parent,
                    out: Out,
                    done: bool = false,

                    pub fn init(scope: *const Parent, out: Out) !Self {
                        return .{ .parent = scope.*, .out = out };
                    }

                    pub fn push(self: *Self, item: In) !Flow {
                        if (self.done) return .done;
                        const parent: *const Parent = &self.parent;
                        var scope = try di.acquire(parent, bindings);
                        defer scope.release();
                        var inner: Inner = try .init(&scope, .{ .owner = self });
                        _ = inner.push(item) catch |err| {
                            inner.release();
                            return err;
                        };
                        try inner.deinit();
                        return if (self.done) .done else .more;
                    }

                    // A local stop ends this item. Only the output can stop the stream.
                    const Receiver = struct {
                        owner: *Self,
                        pub fn push(self: @This(), item: anytype) !Flow {
                            if (self.owner.done) return .done;
                            const flow = try self.owner.out.push(item);
                            self.owner.done = flow == .done;
                            return flow;
                        }
                    };

                    pub fn flush(_: *Self, _: bool) !void {}
                    pub fn deinit(_: *Self) !void {}
                    pub fn release(_: *Self) void {}
                };
            }
        },
    };
}
