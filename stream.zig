//! The stream owns resources. Keep it stationary from open until handle.close().
const di = @import("src/core/di.zig");
const assert = @import("src/core/assert.zig");
pub const Bound = di.Bound;
pub const resource = di.resource;
pub const value = di.value;
pub const Flow = @import("src/core/pipe.zig").Flow;

pub const End = struct {
    pub fn push(_: End, _: void) Flow {
        return .more;
    }
};
pub const end: End = .{};

pub fn map(comptime f: anytype) type {
    return Stream(struct {
        callback: Bound(f, 1),

        pub fn push(ctx: anytype, item: anytype) Flow {
            comptime assert.handled(@TypeOf(item), Bound(f, 1).inputs[0]);
            const mapped = ctx.state.callback.call(.{item});
            if (@TypeOf(mapped) == void) @compileError("map expects a value");
            return ctx.dest.push(mapped);
        }
    });
}

pub fn tap(comptime f: anytype) type {
    return Stream(struct {
        callback: Bound(f, 1),

        pub fn push(ctx: anytype, item: anytype) Flow {
            comptime assert.handled(@TypeOf(item), Bound(f, 1).inputs[0]);
            ctx.state.callback.call(.{item});
            return ctx.dest.push(item);
        }
    });
}

pub fn forEach(comptime f: anytype) type {
    return Stream(struct {
        callback: Bound(f, 1),

        pub fn push(ctx: anytype, item: anytype) Flow {
            comptime assert.handled(@TypeOf(item), Bound(f, 1).inputs[0]);
            ctx.state.callback.call(.{item});
            return .more;
        }
    });
}

pub const Deps = Flat(@TypeOf(.{}));

fn Flat(Groups: type) type {
    return struct {
        const Self = @This();
        pub const empty: Self = .{ .groups = .{} };
        groups: Groups,

        pub fn extend(self: Self, local: anytype) Flat(@TypeOf(.{local} ++ self.groups)) {
            return .{ .groups = .{local} ++ self.groups };
        }

        pub fn get(self: Self, T: type) T {
            inline for (self.groups) |group| {
                const fields = @typeInfo(@TypeOf(group.*)).@"struct".field_types;
                if (comptime di.slot(fields, T)) |i|
                    return if (fields[i] == T) group[i] else &group[i];
            }
            @compileError("missing dependency of type " ++ @typeName(T));
        }
    };
}

// Only the root supplies End. Nested handles borrow their destination per push.
pub fn Pipe(Spec: type) type {
    return struct {
        const Body = Spec;

        pub fn init(deps: anytype) Instance(if (@TypeOf(deps) == @TypeOf(.empty)) Deps else @TypeOf(deps)) {
            if (@TypeOf(deps) == @TypeOf(.empty)) {
                if (deps != .empty) @compileError("expected .empty or dependencies");
                return .{ .deps = .empty };
            }
            return .{ .deps = deps };
        }

        fn Instance(D: type) type {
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

                    pub fn push(h: *Handle, item: anytype) Flow {
                        return h.input.push(end, item);
                    }

                    pub fn close(h: *Handle) void {
                        h.input.flush(end);
                        h.owner.app.close(h.owner.deps);
                    }
                };
            };
        }
    };
}

pub fn Stream(Spec: type) type {
    return Pipe(struct {
        const Self = @This();

        fn open(_: *Self, deps: anytype) !Handle {
            return .{ .state = di.bindFields(deps, Spec, true) };
        }

        fn close(_: *Self, _: anytype) void {}

        const Handle = struct {
            state: Spec,

            pub fn push(self: *Handle, dest: anytype, item: anytype) Flow {
                return Spec.push(.{ .state = &self.state, .dest = dest }, item);
            }

            pub fn flush(self: *Handle, dest: anytype) void {
                if (@hasDecl(Spec, "flush"))
                    Spec.flush(.{ .state = &self.state, .dest = dest });
            }
        };
    });
}

pub fn pipe(comptime ops: anytype) type {
    assert.sequence(@TypeOf(ops));
    const children = blk: {
        var types: [ops.len]type = undefined;
        for (ops, 0..) |Op, i| types[i] = Op.Body;
        break :blk types;
    };
    return Pipe(struct {
        const Self = @This();
        streams: @Tuple(&children),

        fn open(self: *Self, deps: anytype) !Handle {
            var h: Handle = undefined;
            inline for (0..ops.len) |offset| {
                const i = ops.len - offset - 1;
                errdefer self.closeFrom(i + 1, deps);
                h.states[i] = try self.streams[i].open(deps);
            }
            return h;
        }

        fn closeFrom(self: *Self, comptime from: usize, deps: anytype) void {
            inline for (from..ops.len) |i| self.streams[i].close(deps);
        }

        fn close(self: *Self, deps: anytype) void {
            self.closeFrom(0, deps);
        }

        const Handle = struct {
            states: @Tuple(blk: {
                var types: [ops.len]type = undefined;
                for (children, 0..) |Child, i| types[i] = Child.Handle;
                break :blk &types;
            }),

            pub fn push(self: *Handle, dest: anytype, item: anytype) Flow {
                return self.at(0, dest).push(item);
            }

            pub fn flush(self: *Handle, dest: anytype) void {
                inline for (0..ops.len) |i| self.states[i].flush(self.at(i + 1, dest));
            }

            fn at(self: *Handle, comptime i: usize, dest: anytype) Dest(i, @TypeOf(dest)) {
                return .{ .parent = self, .dest = dest };
            }

            fn Dest(comptime i: usize, D: type) type {
                return struct {
                    parent: *Handle,
                    dest: D,

                    pub fn push(d: @This(), item: anytype) Flow {
                        if (i == ops.len) return d.dest.push(item);
                        return d.parent.states[i].push(d.parent.at(i + 1, d.dest), item);
                    }
                };
            }
        };
    });
}

pub fn provide(comptime bindings: anytype, Child: type) type {
    const Local = di.Bindings(di.declarations(@TypeOf(bindings)));
    return Pipe(struct {
        const Self = @This();
        const Handle = Child.Body.Handle;
        local: Local.Storage,
        child: Child.Body,

        fn open(self: *Self, deps: anytype) !Handle {
            const inner = deps.extend(&self.local);
            try Local.acquire(&self.local, inner);
            errdefer Local.release(&self.local, inner);
            return self.child.open(inner);
        }

        fn close(self: *Self, deps: anytype) void {
            const inner = deps.extend(&self.local);
            self.child.close(inner);
            Local.release(&self.local, inner);
        }
    });
}
