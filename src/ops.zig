//! Handlers take injected arguments first. A fallible mapping emits an error union.
//! A typed map or forEach handler must consume it before it can be discarded.
const std = @import("std");
const core = @import("pipe.zig");
const di = @import("di.zig");
const types = @import("utils.zig");
const sources = @import("source.zig");
const workers = @import("workers.zig");

pub const Pipe = core.Pipe;
pub const pipe = core.pipe;
pub const queue = workers.queue;
pub const concurrent = workers.concurrent;
pub const Step = core.Step;
pub const Cancellation = core.Cancellation;
pub const Resource = di.Resource;
pub const resource = di.resource;
pub const fromSlice = sources.fromSlice;
pub const fromProducer = sources.fromProducer;

pub fn map(comptime f: anytype) Pipe {
    const p: Pipe = .step(.{ .handler = f, .step = struct {
        fn apply(_: *void, v: anytype, env: anytype) ?types.mapOutput(f, @TypeOf(v)) {
            return env.call(f, .{v});
        }
    }.apply });
    return p.withMetadata("name", "map");
}

pub fn filter(comptime predicate: anytype) Pipe {
    const p: Pipe = .step(.{ .handler = predicate, .step = struct {
        fn apply(_: *void, v: anytype, env: anytype) ?@TypeOf(v) {
            const keep = env.call(predicate, .{v});
            comptime types.assertPredicate("filter", @TypeOf(keep));
            return if (keep) v else null;
        }
    }.apply });
    return p.withMetadata("name", "filter");
}

pub fn tap(comptime f: anytype) Pipe {
    const p: Pipe = .step(.{ .handler = f, .step = struct {
        fn apply(_: *void, v: anytype, env: anytype) ?@TypeOf(v) {
            const result = env.call(f, .{v});
            comptime types.assertEffect("tap", @TypeOf(result));
            return v;
        }
    }.apply });
    return p.withMetadata("name", "tap");
}

pub fn forEach(comptime f: anytype) Pipe {
    const p: Pipe = .step(.{ .handler = f, .step = struct {
        fn apply(_: *void, v: anytype, env: anytype) void {
            const result = env.call(f, .{v});
            comptime types.assertEffect("forEach", @TypeOf(result));
        }
    }.apply });
    return p.withMetadata("name", "forEach");
}

pub fn drain() Pipe {
    const p: Pipe = .step(.{ .step = struct {
        fn apply(_: *void, _: anytype, _: anytype) void {}
    }.apply });
    return p.withMetadata("name", "drain");
}

pub fn take(comptime n: usize) Pipe {
    const Limit = struct {
        fn stopped(left: *const usize) bool {
            return left.* == 0;
        }
        fn push(left: *usize, input: anytype, _: anytype, out: anytype) void {
            comptime types.assertHandled(@TypeOf(input).Item, null);
            const before = left.*;
            if (before == 0) return;
            if (input == .item and n > 0) {
                left.* = before - 1;
                out.push(input);
                if (before > 1) return;
            }
            left.* = 0;
            if (!out.stopped()) out.push(.end);
        }
    };
    // A zero limit consumes one event to send an empty end. Zero state means closed.
    const p: Pipe = .init(.{ .state = @as(usize, @max(n, 1)), .push = Limit.push, .stopped = Limit.stopped });
    return p.withMetadata("name", "take");
}

pub fn takeWhile(comptime predicate: anytype) Pipe {
    const While = struct {
        fn stopped(closed: *const bool) bool {
            return closed.*;
        }
        fn push(closed: *bool, input: anytype, env: anytype, out: anytype) void {
            if (input == .item) {
                comptime types.assertHandled(@TypeOf(input).Item, types.parameter(predicate, 1));
                const keep = env.call(predicate, .{input.item});
                comptime types.assertPredicate("takeWhile", @TypeOf(keep));
                if (keep) return out.push(input);
            }
            closed.* = true;
            out.push(.end);
        }
    };
    const p: Pipe = .init(.{ .state = false, .push = While.push, .stopped = While.stopped });
    return p.withMetadata("name", "takeWhile");
}

pub fn skip(comptime n: usize) Pipe {
    const p: Pipe = .step(.{ .state = n, .step = struct {
        fn apply(left: *usize, v: anytype, _: anytype) ?@TypeOf(v) {
            if (left.* == 0) return v;
            left.* -= 1;
            return null;
        }
    }.apply });
    return p.withMetadata("name", "skip");
}

pub fn flatten() Pipe {
    const p: Pipe = .init(.{ .output = types.element, .push = struct {
        fn push(_: *void, input: anytype, _: anytype, out: anytype) void {
            if (input == .end) return out.push(.end);
            for (input.item) |v| {
                if (out.stopped()) break;
                out.push(.{ .item = v });
            }
        }
    }.push });
    return p.withMetadata("name", "flatten");
}

pub fn scan(comptime seed: anytype, comptime f: anytype) Pipe {
    const A = types.Accumulator("scan", @TypeOf(seed), f);
    const initial = if (di.isResource(@TypeOf(seed))) seed else @as(A, seed);
    const p: Pipe = .step(.{ .handler = f, .state = initial, .step = struct {
        fn apply(state: *A, v: anytype, env: anytype) ?A {
            const next = env.call(f, .{ state.*, v });
            comptime types.assertReducer("scan", A, @TypeOf(next));
            state.* = next;
            return state.*;
        }
    }.apply });
    return p.withMetadata("name", "scan");
}

pub fn fold(comptime seed: anytype, comptime f: anytype) Pipe {
    const A = types.Accumulator("fold", @TypeOf(seed), f);
    const initial = if (di.isResource(@TypeOf(seed))) seed else @as(A, seed);
    const Fold = struct {
        fn output(In: type, _: type) type {
            types.assertHandled(In, types.parameter(f, 1));
            return A;
        }
        fn push(state: *A, input: anytype, env: anytype, out: anytype) void {
            switch (input) {
                .item => |v| {
                    const next = env.call(f, .{ state.*, v });
                    comptime types.assertReducer("fold", A, @TypeOf(next));
                    state.* = next;
                },
                .end => {
                    out.push(.{ .item = state.* });
                    if (!out.stopped()) out.push(.end);
                },
            }
        }
    };
    const p: Pipe = .init(.{ .state = initial, .output = Fold.output, .push = Fold.push });
    return p.withMetadata("name", "fold");
}

/// A route chooses the first matching case, even if the case has stopped.
pub fn when(comptime f: anytype, comptime ops: anytype) struct { predicate: @TypeOf(f), pipe: @TypeOf(ops) } {
    return .{ .predicate = f, .pipe = ops };
}

pub fn otherwise(comptime ops: anytype) @TypeOf(when(null, ops)) {
    return when(null, ops);
}

pub fn branch(comptime paths: anytype) Pipe {
    return fanOut(.branch, paths);
}

pub fn route(comptime cases: anytype) Pipe {
    return fanOut(.route, cases);
}

fn fanOut(comptime mode: types.Kind, comptime paths: anytype) Pipe {
    const children = comptime types.pipes(paths, mode);
    const parallel = comptime types.parallel(&children);
    const Fan = struct {
        fn State(In: type, Env: type, Out: type) type {
            const Path = if (parallel) workers.Join(paths.len).Path(output(In, Env), Out) else void;
            return struct {
                pub const children_pipes = children;
                const initial = types.Paths(&children, In, Env, Path).initial;
                out: Out = undefined,
                items: di.Values(@TypeOf(initial)) = undefined,
                ended: bool = false,
                shared: if (parallel) workers.Join(paths.len) else void = if (parallel) .{} else {},
                pub fn acquire(s: *@This(), env: anytype) !void {
                    if (parallel) {
                        s.shared = .{};
                        s.out.link().retain();
                        inline for (children, 0..) |child, i| {
                            if (child.implementation.parallel) s.items[i].out = s.shared.path(output(In, Env), i, s.out);
                        }
                    }
                    try di.acquireAll(initial, &s.items, env, null);
                    s.ended = allStopped(s);
                }
                pub fn release(s: *@This(), env: anytype) void {
                    di.releaseAll(initial, &s.items, env, null);
                }
            };
        }
        fn output(In: type, Env: type) type {
            if (mode == .route and types.fallible(In) and @TypeOf(paths[paths.len - 1].predicate) != @TypeOf(null))
                @compileError("route needs otherwise to handle every error item");
            var T: type = void;
            for (paths, children) |path, child| {
                if (mode == .route and @TypeOf(path.predicate) != @TypeOf(null))
                    types.assertPredicate("when", di.Output(path.predicate, &.{In}));
                const U = types.output(child, In, Env);
                if (U == void) continue;
                if (T != void and T != U)
                    @compileError(@tagName(mode) ++ " expects its paths to emit one type, found " ++ @typeName(T) ++ " and " ++ @typeName(U));
                T = U;
            }
            return T;
        }

        fn stopped(s: anytype) bool {
            return s.ended;
        }
        fn allStopped(s: anytype) bool {
            if (parallel) return false;
            inline for (children, 0..) |child, i| if (!child.stopped(&s.items[i])) return false;
            return true;
        }

        fn push(s: anytype, input: anytype, env: anytype, out: anytype) void {
            const T = output(@TypeOf(input).Item, @TypeOf(env.*));
            const Joined = struct {
                parent: @TypeOf(out),
                pub fn retire(_: @This()) void {}
                pub fn stopped(j: @This()) bool {
                    return T != void and j.parent.stopped();
                }
                pub fn push(j: @This(), step: Step(T)) void {
                    if (step == .item) j.parent.push(step);
                }
            };
            var matched = false;
            inline for (paths, children, 0..) |path, child, i| {
                var send = true;
                if (mode == .route and input == .item) {
                    send = !matched and (@TypeOf(path.predicate) == @TypeOf(null) or env.call(path.predicate, .{input.item}));
                    if (send) matched = true;
                }
                const state = &s.items[i];
                if (send and !child.stopped(state)) {
                    const down = if (parallel) s.shared.path(T, i, out) else Joined{ .parent = out };
                    child.push(state, input, env, down);
                    if (parallel) {
                        if (child.stopped(state)) down.retire();
                    } else if (down.stopped()) return;
                }
            }
            if (input != .end and !allStopped(s)) return;
            s.ended = true;
            if (parallel) s.shared.path(T, 0, out).release() else if (T != void) out.push(.end);
        }
    };
    const p: Pipe = .init(.{ .state = Fan.State, .output = Fan.output, .push = Fan.push, .stopped = Fan.stopped, .parallel = parallel });
    return p.withMetadata("name", @tagName(mode));
}
