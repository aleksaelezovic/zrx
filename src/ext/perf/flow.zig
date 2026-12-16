//! Insert a normal synchronous operator before each declared stage. The
//! original stages receive ordinary cursors, including across boundaries.
const metadata = @import("../../inspection/metadata.zig");
const std = @import("std");
const z = @import("../../root.zig");
const tree = @import("tree.zig");

pub const Sample = struct {
    started: usize = 0,
    finished: usize = 0,
    pushes: usize = 0,
    narrowed: usize = 0,
};

fn add(field: *usize, n: usize) void {
    _ = @atomicRmw(usize, field, .Add, n, .monotonic);
}

fn Count(R: type, id: usize, Next: type) type {
    return struct {
        pub const zrx_operator = "perf.count";
        pub const zrx_inspection = metadata.forwarding(@This());
        const Op = @This();

        pub fn Stage(Env: type, In: type) type {
            if (!z.di.has(Env, *R)) @compileError("perf.measured: pass a pointer to perf.Report(@TypeOf(app)) in run bindings");
            const S = metadata.stage(Next, Env, In);
            return struct {
                pub const Output = In;
                pub const zrx_narrow = if (@hasDecl(S, "zrx_narrow")) S.zrx_narrow else void;
                const Self = @This();
                sample: *Sample,
                pushes: usize = 0,

                pub fn init(self: *Self, _: *const Op, env: Env) void {
                    self.* = .{ .sample = &z.di.get(env, *R).samples[id] };
                    add(&self.sample.started, 1);
                }

                pub fn narrow(self: *Self, source: *const zrx_narrow) zrx_narrow {
                    add(&self.sample.narrowed, 1);
                    return source.*;
                }

                pub fn push(self: *Self, item: In, down: anytype) !z.Flow {
                    self.pushes +%= 1;
                    return down.push(item);
                }

                pub fn finish(self: *Self, _: anytype) !void {
                    add(&self.sample.pushes, self.pushes);
                    add(&self.sample.finished, 1);
                }
            };
        }
    };
}

fn Parts(R: type, first: usize, Original: type) type {
    const children = z.di.types(Original);
    var types: [children.len]type = undefined;
    var at = first;
    for (children, &types) |P, *T| {
        T.* = Pipe(R, at, P);
        at = afterPipe(R, at, P);
    }
    return @Tuple(&types);
}

fn Replacement(R: type, id: usize, Op: type) type {
    const Original = tree.Children(Op);
    if (z.di.types(Original).len == 0) return Op;
    if (!@hasField(@TypeOf(z.meta.facts(Op).subpipes), "replace"))
        @compileError("perf.measured: declare subpipes.replace(op, parts) to measure inside '" ++ Op.zrx_operator ++ "'");
    const Mapped = Parts(R, id + 1, Original);
    return @TypeOf(z.meta.facts(Op).subpipes.replace(@as(Op, undefined), @as(Mapped, undefined)));
}

fn afterPipe(R: type, first: usize, P: type) usize {
    var at = first;
    for (z.di.types(@FieldType(P, "ops"))) |_| at = R.sites[at].end;
    return at;
}

fn Pipe(R: type, first: usize, P: type) type {
    @setEvalBranchQuota(z.di.quota);
    const ops = z.di.types(@FieldType(P, "ops"));
    var types: [2 * ops.len]type = undefined;
    var at = first;
    for (ops, 0..) |Op, i| {
        const T = Replacement(R, at, Op);
        types[2 * i] = Count(R, at, T);
        types[2 * i + 1] = T;
        at = R.sites[at].end;
    }
    return z.operator.Pipe(@Tuple(&types));
}

fn counted(R: type, comptime first: usize, original: anytype) Pipe(R, first, @TypeOf(original)) {
    var result: Pipe(R, first, @TypeOf(original)) = undefined;
    comptime var at = first;
    inline for (original.ops, 0..) |op, i| {
        result.ops[2 * i] = .{};
        const Op = @TypeOf(op);
        if (comptime z.di.types(tree.Children(Op)).len == 0) {
            result.ops[2 * i + 1] = op;
        } else {
            const hooks = comptime z.meta.facts(Op).subpipes;
            const original_parts = hooks.get(op);
            var parts: Parts(R, at + 1, @TypeOf(original_parts)) = undefined;
            comptime var child = at + 1;
            inline for (original_parts, 0..) |part, j| {
                parts[j] = counted(R, child, part);
                child = comptime afterPipe(R, child, @TypeOf(part));
            }
            result.ops[2 * i + 1] = hooks.replace(op, parts);
        }
        at = R.sites[at].end;
    }
    return result;
}

fn after(R: type, first: usize, App: type) usize {
    if (@hasField(App, "pipe")) return afterPipe(R, first, @FieldType(App, "pipe"));
    var at = first;
    for (z.di.types(@FieldType(App, "programs"))) |P| at = after(R, at, P);
    return at;
}

pub fn Measured(R: type, first: usize, App: type) type {
    @setEvalBranchQuota(z.di.quota);
    if (@hasField(App, "pipe")) {
        const P = Pipe(R, first, @FieldType(App, "pipe"));
        return @TypeOf(z.program(@as(@FieldType(App, "source"), undefined), @as(P, undefined)).provide(@as(@FieldType(App, "bindings"), undefined)));
    }
    const members = z.di.types(@FieldType(App, "programs"));
    var types: [members.len]type = undefined;
    var at = first;
    for (members, &types) |M, *T| {
        T.* = Measured(R, at, M);
        at = after(R, at, M);
    }
    return @TypeOf(z.system(@as(@Tuple(&types), undefined)));
}

pub fn measure(R: type, comptime first: usize, app: anytype) Measured(R, first, @TypeOf(app)) {
    if (@hasField(@TypeOf(app), "pipe")) return z.program(app.source, counted(R, first, app.pipe)).provide(app.bindings);
    var result: Measured(R, first, @TypeOf(app)) = undefined;
    comptime var at = first;
    inline for (app.programs, 0..) |member, i| {
        result.programs[i] = measure(R, at, member);
        at = comptime after(R, at, @TypeOf(member));
    }
    return result;
}
