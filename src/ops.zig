//! const total = z.pipe(.{ z.filter(even), z.fold(0, add), z.forEach(store) });
//! try total.run(z.fromSlice(items), .{&result});
//!
//! A Step carries an optional item and .more or .done. An error union is
//! an ordinary item. A failed push aborts the run without a final emission.
//! Leading handler parameters are injected by type. Resources are acquired
//! before the source runs and released in reverse order on every exit.
const std = @import("std");
const core = @import("pipe.zig");
const di = @import("di.zig");
const types = @import("utils.zig");
const sources = @import("source.zig");

pub const Pipe = core.Pipe;
pub const pipe = core.pipe;
pub const Step = core.Step;
pub const Flow = core.Flow;
pub const Cancellation = core.Cancellation;
pub const Resource = di.Resource;
pub const resource = di.resource;
pub const fromSlice = sources.fromSlice;
pub const fromProducer = sources.fromProducer;

pub fn map(comptime f: anytype) Pipe {
    const p: Pipe = .step(.{ .step = struct {
        fn apply(_: *void, input: anytype, env: anytype) Step(types.mapOutput(f, @TypeOf(input).Item)) {
            if (input.item) |v| return .{ .item = env.call(f, .{v}) };
            return .{};
        }
    }.apply });
    return p.withMetadata("name", "map");
}

pub fn filter(comptime predicate: anytype) Pipe {
    const p: Pipe = .step(.{ .step = struct {
        fn apply(_: *void, input: anytype, env: anytype) @TypeOf(input) {
            const v = input.item orelse return .{};
            const keep = env.call(predicate, .{v});
            comptime types.assertPredicate("filter", @TypeOf(keep));
            return if (keep) input else .{};
        }
    }.apply });
    return p.withMetadata("name", "filter");
}

pub fn tap(comptime f: anytype) Pipe {
    const p: Pipe = .step(.{ .step = struct {
        fn apply(_: *void, input: anytype, env: anytype) @TypeOf(input) {
            if (input.item) |v| {
                const result = env.call(f, .{v});
                comptime types.assertEffect("tap", @TypeOf(result));
            }
            return input;
        }
    }.apply });
    return p.withMetadata("name", "tap");
}

pub fn forEach(comptime f: anytype) Pipe {
    const p: Pipe = .step(.{ .step = struct {
        fn apply(_: *void, input: anytype, env: anytype) Step(void) {
            if (input.item) |v| {
                const result = env.call(f, .{v});
                comptime types.assertEffect("forEach", @TypeOf(result));
            }
            return .{};
        }
    }.apply });
    return p.withMetadata("name", "forEach");
}

pub fn drain() Pipe {
    const p: Pipe = .step(.{ .step = struct {
        fn apply(_: *void, _: anytype, _: anytype) Step(void) {
            return .{};
        }
    }.apply });
    return p.withMetadata("name", "drain");
}

pub fn take(comptime n: usize) Pipe {
    // Zero remaining means closed. take(0) gets one push to send an empty end.
    const p: Pipe = .init(.{ .remembers_stop = true, .state = @as(usize, @max(1, n)), .push = struct {
        fn push(left: *usize, input: anytype, _: anytype, out: anytype) !Flow {
            if (left.* == 0) return .done;
            errdefer left.* = 0;
            left.* = if (input.flow == .done) 0 else left.* - 1;
            const next = @TypeOf(input){
                .item = if (n == 0) null else input.item,
                .flow = if (left.* == 0) .done else .more,
            };
            if (try out.push(next) == .done) left.* = 0;
            return if (left.* == 0) .done else .more;
        }
    }.push });
    return p.withMetadata("name", "take");
}

pub fn takeWhile(comptime predicate: anytype) Pipe {
    const p: Pipe = .step(.{ .step = struct {
        fn apply(_: *void, input: anytype, env: anytype) @TypeOf(input) {
            const v = input.item orelse return input;
            const keep = env.call(predicate, .{v});
            comptime types.assertPredicate("takeWhile", @TypeOf(keep));
            return if (keep) input else .{ .flow = .done };
        }
    }.apply });
    return p.withMetadata("name", "takeWhile");
}

pub fn skip(comptime n: usize) Pipe {
    const Skip = struct {
        fn narrow(items: anytype) @TypeOf(items) {
            return items[@min(n, items.len)..];
        }

        fn apply(left: *usize, input: anytype, _: anytype) @TypeOf(input) {
            if (left.* == 0) return input;
            if (input.item != null) left.* -= 1;
            return .{};
        }
    };
    const p: Pipe = .step(.{ .state = n, .step = Skip.apply, .narrow = Skip.narrow });
    return p.withMetadata("name", "skip");
}

pub fn flatten() Pipe {
    const p: Pipe = .init(.{ .output = types.element, .push = struct {
        fn push(_: *void, input: anytype, _: anytype, out: anytype) !Flow {
            if (input.item) |items| {
                for (items) |v| if (try out.push(.{ .item = v }) == .done) return .done;
            }
            if (input.flow == .done) _ = try out.push(.{ .flow = .done });
            return input.flow;
        }
    }.push });
    return p.withMetadata("name", "flatten");
}

pub fn scan(comptime seed: anytype, comptime f: anytype) Pipe {
    const A = types.Accumulator("scan", @TypeOf(seed), f);
    const initial = if (di.isResource(@TypeOf(seed))) seed else @as(A, seed);
    const p: Pipe = .step(.{ .state = initial, .step = struct {
        fn apply(state: *A, input: anytype, env: anytype) Step(A) {
            const v = input.item orelse return .{};
            const next = env.call(f, .{ state.*, v });
            comptime types.assertReducer("scan", A, @TypeOf(next));
            state.* = next;
            return .{ .item = next };
        }
    }.apply });
    return p.withMetadata("name", "scan");
}

pub fn fold(comptime seed: anytype, comptime f: anytype) Pipe {
    const A = types.Accumulator("fold", @TypeOf(seed), f);
    const initial = if (di.isResource(@TypeOf(seed))) seed else @as(A, seed);
    const p: Pipe = .step(.{ .state = initial, .step = struct {
        fn apply(state: *A, input: anytype, env: anytype) Step(A) {
            if (input.item) |v| {
                const next = env.call(f, .{ state.*, v });
                comptime types.assertReducer("fold", A, @TypeOf(next));
                state.* = next;
            }
            return if (input.flow == .done) .{ .item = state.* } else .{};
        }
    }.apply });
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
    const states = types.states(&children);
    const State = struct {
        pipes: di.Value(@TypeOf(states)) = undefined,
        open: [paths.len]bool = @splat(true),

        pub fn acquire(s: *@This(), env: anytype) !void {
            s.* = .{};
            try states.acquire(&s.pipes, env);
        }

        pub fn release(s: *@This(), env: anytype) void {
            states.release(&s.pipes, env);
        }
    };
    const Fan = struct {
        fn output(In: type, Env: type) type {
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

        fn push(s: *State, input: anytype, env: anytype, out: anytype) !Flow {
            const T = output(@TypeOf(input).Item, @TypeOf(env.*));
            // Each path owns its end. Only the parent can end the shared output.
            const Joined = struct {
                out: @TypeOf(out),
                stopped: bool = false,

                pub fn push(j: *@This(), step: Step(T)) !Flow {
                    if (step.item) |v| j.stopped = try j.out.push(Step(T){ .item = v }) == .done;
                    return if (j.stopped) .done else step.flow;
                }
            };
            var joined = Joined{ .out = out };
            var matched = false;
            inline for (paths, children, 0..) |path, child, i| {
                var next = input;
                if (mode == .route) {
                    if (input.item) |v| {
                        const fallback = @TypeOf(path.predicate) == @TypeOf(null);
                        if (!matched and (fallback or env.call(path.predicate, .{v}))) {
                            matched = true;
                        } else next.item = null;
                    }
                }
                // A path that remembers its stop already guards its own input.
                // Keep its answer for deciding when the shared output ends.
                const remembers_stop = child.implementation.remembers_stop;
                if ((remembers_stop or s.open[i]) and (next.item != null or next.flow == .done)) {
                    const flow = try child.push(&s.pipes[i], next, env, &joined);
                    const open = flow == .more and next.flow == .more;
                    if (remembers_stop or !open) s.open[i] = open;
                    if (joined.stopped) return .done;
                }
            }
            inline for (s.open) |open| if (open) return .more;
            if (T != void) _ = try out.push(Step(T){ .flow = .done });
            return .done;
        }
    };
    const p: Pipe = .init(.{ .state = Resource(State){}, .output = Fan.output, .push = Fan.push });
    return p.withMetadata("name", @tagName(mode));
}
