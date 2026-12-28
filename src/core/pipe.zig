//! A pipe owns resources at a stable address. Its open handle holds execution state.
const assert = @import("assert.zig");
const di = @import("di.zig");
const types = @import("types.zig");
const sources = @import("source.zig");

pub const Flow = enum { more, done };
const Deps = di.Deps;
const End = struct {
    pub fn push(_: End, _: void) Flow {
        return .more;
    }
};
const end: End = .{};

/// A source borrows the open root. Only the outer provider can supply its dependencies.
pub fn run(comptime app: type, input: anytype) !void {
    const Source = @TypeOf(input);
    assert.source(Source);
    var owner = app.init(.empty);
    var handle = try owner.open();
    defer handle.close();
    const Handle = @TypeOf(handle);
    const Context = *align(@alignOf(Handle)) opaque {
        pub fn get(ctx: *align(@alignOf(Handle)) @This(), T: type) T {
            const h: *Handle = @ptrCast(ctx);
            return h.get(T);
        }
        pub inline fn push(ctx: *align(@alignOf(Handle)) @This(), item: Source.Item) Flow {
            const h: *Handle = @ptrCast(ctx);
            return h.push(item);
        }
    };
    sources.invoke(input, @as(Context, @ptrCast(&handle)));
}

// Only the root supplies End. Nested handles borrow their destination per push.
pub fn Pipe(Implementation: type) type {
    return struct {
        const Spec = Implementation;

        pub fn init(deps: anytype) Instance(if (@TypeOf(deps) == @TypeOf(.empty)) Deps else @TypeOf(deps)) {
            if (@TypeOf(deps) == @TypeOf(.empty)) {
                if (deps != .empty) @compileError("expected .empty or dependencies");
                return .{ .deps = .empty };
            }
            return .{ .deps = deps };
        }

        fn Instance(D: type) type {
            @setEvalBranchQuota(types.branch_quota);
            return struct {
                const Self = @This();
                deps: D,
                app: Spec = undefined,

                pub fn open(self: *Self) !Handle {
                    return .{ .owner = self, .input = try self.app.open(self.deps) };
                }

                const Handle = struct {
                    owner: *Self,
                    input: Spec.Handle,

                    pub fn get(h: *Handle, T: type) T {
                        if (@hasDecl(Spec, "view")) return h.owner.app.view(h.owner.deps).get(T);
                        return h.owner.deps.get(T);
                    }

                    pub inline fn push(h: *Handle, item: anytype) Flow {
                        return h.input.push(.{ .owner = &h.owner.app, .deps = h.owner.deps, .dest = end }, item);
                    }

                    pub fn close(h: *Handle) void {
                        h.input.flush(.{ .owner = &h.owner.app, .deps = h.owner.deps, .dest = end });
                        h.owner.app.close(h.owner.deps);
                    }
                };
            };
        }
    };
}

/// Bind required fields once on open. Defaulted fields keep private state.
/// Optional flush runs on close, even after .done. If a stream must suppress
/// pending output after a stop it should remember the stop in its state.
pub fn Stream(Spec: type) type {
    return Pipe(struct {
        const Self = @This();

        fn open(_: *Self, deps: anytype) !Handle {
            return .{ .state = di.bindFields(deps, Spec) };
        }

        fn close(_: *Self, _: anytype) void {}

        const Handle = struct {
            state: Spec,

            pub inline fn push(self: *Handle, ctx: anytype, item: anytype) Flow {
                return Spec.push(.{ .state = &self.state, .dest = ctx.dest, .deps = ctx.deps }, item);
            }

            pub fn flush(self: *Handle, ctx: anytype) void {
                if (@hasDecl(Spec, "flush"))
                    Spec.flush(.{ .state = &self.state, .dest = ctx.dest, .deps = ctx.deps });
            }
        };
    });
}

fn asPipe(comptime child: anytype) type {
    return if (@TypeOf(child) == type) child else pipe(child);
}

pub fn pipe(comptime ops: anytype) type {
    @setEvalBranchQuota(types.branch_quota);
    assert.sequence(@TypeOf(ops));
    const children = blk: {
        var list: [ops.len]type = undefined;
        for (ops, 0..) |Op, i| list[i] = asPipe(Op).Spec;
        break :blk list;
    };
    return Pipe(struct {
        const Self = @This();
        streams: @Tuple(&children),

        // Store handles in opening order. This keeps an accumulator before
        // the indexed batch buffer so LLVM can keep it in registers.
        fn reverse(comptime i: usize) comptime_int {
            return children.len - 1 - i;
        }

        fn open(self: *Self, deps: anytype) !Handle {
            var h: Handle = undefined;
            inline for (0..children.len) |offset| {
                const i = reverse(offset);
                errdefer self.closeFrom(i + 1, deps);
                h.states[offset] = try self.streams[i].open(deps);
            }
            return h;
        }

        fn closeFrom(self: *Self, comptime from: usize, deps: anytype) void {
            inline for (from..children.len) |i| self.streams[i].close(deps);
        }

        fn close(self: *Self, deps: anytype) void {
            self.closeFrom(0, deps);
        }

        const Handle = struct {
            states: @Tuple(blk: {
                var list: [children.len]type = undefined;
                for (children, 0..) |Child, i| list[reverse(i)] = Child.Handle;
                break :blk &list;
            }),

            pub inline fn push(self: *Handle, ctx: anytype, item: anytype) Flow {
                return self.at(0, ctx).push(item);
            }

            pub fn flush(self: *Handle, ctx: anytype) void {
                inline for (0..children.len) |i| self.states[reverse(i)].flush(self.at(i, ctx).context());
            }

            fn at(self: *Handle, comptime i: usize, ctx: anytype) Dest(i, @TypeOf(ctx)) {
                return .{ .parent = self, .outer = ctx };
            }

            fn Dest(comptime i: usize, C: type) type {
                return struct {
                    parent: *Handle,
                    outer: C,

                    fn context(d: @This()) struct { owner: *children[i], deps: @FieldType(C, "deps"), dest: Dest(i + 1, C) } {
                        return .{ .owner = &d.outer.owner.streams[i], .deps = d.outer.deps, .dest = d.parent.at(i + 1, d.outer) };
                    }

                    pub fn push(d: @This(), item: anytype) Flow {
                        if (i == children.len) return d.outer.dest.push(item);
                        return d.parent.states[reverse(i)].push(d.context(), item);
                    }
                };
            }
        };
    });
}

/// Keep local resources alive through child flush and close.
pub fn provide(comptime bindings: anytype, comptime child_pipe: anytype) type {
    const Child = asPipe(child_pipe);
    const Local = di.Bindings(di.declarations(@TypeOf(bindings)));
    return Pipe(struct {
        const Self = @This();
        const Handle = struct {
            child: Child.Spec.Handle,

            pub fn push(h: *Handle, ctx: anytype, item: anytype) Flow {
                return h.child.push(.{ .owner = &ctx.owner.child, .deps = ctx.owner.view(ctx.deps), .dest = ctx.dest }, item);
            }
            pub fn flush(h: *Handle, ctx: anytype) void {
                h.child.flush(.{ .owner = &ctx.owner.child, .deps = ctx.owner.view(ctx.deps), .dest = ctx.dest });
            }
        };

        pub fn view(self: *Self, deps: anytype) @TypeOf(deps.extend(&self.local)) {
            return deps.extend(&self.local);
        }

        local: Local.Storage,
        child: Child.Spec,

        fn open(self: *Self, deps: anytype) !Handle {
            const inner = self.view(deps);
            try Local.acquire(&self.local, inner);
            errdefer Local.release(&self.local, inner);
            return .{ .child = try self.child.open(inner) };
        }

        fn close(self: *Self, deps: anytype) void {
            const inner = self.view(deps);
            self.child.close(inner);
            Local.release(&self.local, inner);
        }
    });
}

/// Open a fresh provider for each item. Only downstream can stop the outer pipe.
/// Consume borrowed results during the push, before the local provider closes.
/// Acquisition errors go directly to the next stream as error items.
pub fn using(comptime bindings: anytype, comptime child_pipe: anytype) type {
    const Provider = provide(bindings, child_pipe).Spec;
    return Stream(struct {
        pub fn push(ctx: anytype, item: anytype) Flow {
            var local: Provider = undefined;
            var child = local.open(ctx.deps) catch |err| return ctx.dest.push(err);
            defer local.close(ctx.deps);

            var flow: Flow = .more;
            const Forward = struct {
                answer: *Flow,
                next: @TypeOf(ctx.dest),
                pub fn push(d: @This(), x: anytype) Flow {
                    if (d.answer.* == .done) return .done;
                    d.answer.* = d.next.push(x);
                    return d.answer.*;
                }
            };
            const inner = .{ .owner = &local, .deps = ctx.deps, .dest = Forward{ .answer = &flow, .next = ctx.dest } };
            _ = child.push(inner, item);
            child.flush(inner);
            return flow;
        }
    });
}
