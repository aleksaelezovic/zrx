//! Handlers take injected arguments first. A fallible mapping emits an error union.
//! A typed map or forEach handler must consume it before it can be discarded.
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
    const p: Pipe = .init(struct {
        pub fn Output(In: type, _: type) type {
            const T = di.Output(f, &.{In});
            types.assertHandled(In, types.parameter(f, 1));
            if (T == void) @compileError("map expects a handler that returns a value: use tap or forEach for an effect");
            return T;
        }
        pub fn push(ctx: anytype, step: anytype) void {
            ctx.emit(switch (step) {
                .item => |v| .{ .item = ctx.env.call(f, .{v}) },
                .end => .end,
            });
        }
    });
    return p.withMetadata("name", "map");
}

pub fn filter(comptime predicate: anytype) Pipe {
    const p: Pipe = .init(struct {
        pub fn push(ctx: anytype, step: anytype) void {
            if (step == .end) return ctx.emit(.end);
            comptime types.assertHandled(@TypeOf(step).Item, types.parameter(predicate, 1));
            const keep = ctx.env.call(predicate, .{step.item});
            comptime types.assertPredicate("filter", @TypeOf(keep));
            if (keep) ctx.emit(step);
        }
    });
    return p.withMetadata("name", "filter");
}

pub fn tap(comptime f: anytype) Pipe {
    return effect(.tap, f);
}

pub fn forEach(comptime f: anytype) Pipe {
    return effect(.forEach, f);
}

fn effect(comptime mode: enum { tap, forEach }, comptime f: anytype) Pipe {
    const p: Pipe = .init(struct {
        pub fn Output(In: type, _: type) type {
            types.assertHandled(In, types.parameter(f, 1));
            types.assertEffect(@tagName(mode), di.Output(f, &.{In}));
            return if (mode == .tap) In else void;
        }
        pub fn push(ctx: anytype, step: anytype) void {
            if (step == .item) ctx.env.call(f, .{step.item});
            if (mode == .tap) ctx.emit(step);
        }
    });
    return p.withMetadata("name", @tagName(mode));
}

pub fn drain() Pipe {
    const p: Pipe = .step(.{ .step = struct {
        fn apply(_: *void, _: anytype, _: anytype) void {}
    }.apply });
    return p.withMetadata("name", "drain");
}

pub fn take(comptime n: usize) Pipe {
    const p: Pipe = .init(struct {
        // Even a zero limit receives one event to close the output.
        pub const initial: usize = @max(n, 1);
        pub fn stopped(left: *const usize) bool {
            return left.* == 0;
        }
        pub fn push(ctx: anytype, step: anytype) void {
            comptime types.assertHandled(@TypeOf(step).Item, null);
            const before = ctx.state;
            if (before == 0) return;
            if (step == .item and n > 0) {
                ctx.state = before - 1;
                ctx.emit(step);
                if (before > 1) return;
            }
            ctx.state = 0;
            if (!ctx.down.stopped()) ctx.emit(.end);
        }
    });
    return p.withMetadata("name", "take");
}

pub fn takeWhile(comptime predicate: anytype) Pipe {
    const p: Pipe = .init(struct {
        pub const initial = false;
        pub fn stopped(closed: *const bool) bool {
            return closed.*;
        }
        pub fn push(ctx: anytype, step: anytype) void {
            if (step == .item) {
                comptime types.assertHandled(@TypeOf(step).Item, types.parameter(predicate, 1));
                const keep = ctx.env.call(predicate, .{step.item});
                comptime types.assertPredicate("takeWhile", @TypeOf(keep));
                if (keep) return ctx.emit(step);
            }
            ctx.state = true;
            ctx.emit(.end);
        }
    });
    return p.withMetadata("name", "takeWhile");
}

pub fn skip(comptime n: usize) Pipe {
    const stream: Pipe = .step(.{ .state = n, .step = struct {
        fn apply(left: *usize, v: anytype, _: anytype) ?@TypeOf(v) {
            if (left.* == 0) return v;
            left.* -= 1;
            return null;
        }
    }.apply });

    const p: Pipe = .init(struct {
        const Fallback = stream.implementation;
        pub const parallel = Fallback.parallel;
        pub const Output = Fallback.Output;
        pub const push = Fallback.push;
        pub const stopped = Fallback.stopped;

        pub fn run(env: anytype, up: anytype, out: anytype) !void {
            const Up = @TypeOf(up.*);
            if (Up != core.SourceRun(sources.Slice(Up.Item))) return Fallback.run(env, up, out);
            // Run a view so release still sees the original source.
            const items = up.src.items;
            var tail = sources.fromSlice(items[@min(n, items.len)..]);
            return (Up{ .src = &tail }).run(env, out);
        }
    });
    return p.withMetadata("name", "skip");
}

pub fn flatten() Pipe {
    const p: Pipe = .init(struct {
        pub const Output = types.element;
        pub fn push(ctx: anytype, step: anytype) void {
            if (step == .end) return ctx.emit(.end);
            for (step.item) |v| {
                if (ctx.down.stopped()) break;
                ctx.emit(.{ .item = v });
            }
        }
    });
    return p.withMetadata("name", "flatten");
}

/// Emit the accumulator after each item. A type names a seed supplied to run.
pub fn scan(comptime seed: anytype, comptime f: anytype) Pipe {
    return reduce(.scan, seed, f);
}

/// Emit the accumulator once at the end, even when the input is empty.
pub fn fold(comptime seed: anytype, comptime f: anytype) Pipe {
    return reduce(.fold, seed, f);
}

fn reduce(comptime mode: enum { scan, fold }, comptime seed: anytype, comptime f: anytype) Pipe {
    const name = @tagName(mode);
    const A = types.Accumulator(name, seed, f);
    const p: Pipe = .init(struct {
        pub const initial = if (@TypeOf(seed) == type) seed else @as(A, seed);

        pub fn Output(In: type, _: type) type {
            types.assertHandled(In, types.parameter(f, 1));
            return A;
        }
        pub fn push(ctx: anytype, step: anytype) void {
            switch (step) {
                .item => |v| {
                    const next = ctx.env.call(f, .{ ctx.state, v });
                    comptime types.assertReducer(name, A, @TypeOf(next));
                    ctx.state = next;
                    if (mode == .scan) ctx.emit(.{ .item = next });
                },
                .end => {
                    if (mode == .fold) ctx.emit(.{ .item = ctx.state });
                    if (!ctx.down.stopped()) ctx.emit(.end);
                },
            }
        }
    });
    return p.withMetadata("name", name);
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
    const p: Pipe = .init(struct {
        pub const parallel = core.hasWorkers(&children);
        pub fn Output(In: type, Env: type) type {
            if (mode == .route and types.fallible(In) and @TypeOf(paths[paths.len - 1].predicate) != @TypeOf(null))
                @compileError("route needs otherwise to handle every error item");
            var T: type = void;
            for (paths, children) |path, child| {
                if (mode == .route and @TypeOf(path.predicate) != @TypeOf(null))
                    types.assertPredicate("when", di.Output(path.predicate, &.{In}));
                const U = child.implementation.Output(In, Env);
                if (U == void) continue;
                if (T != void and T != U)
                    @compileError(@tagName(mode) ++ " expects its paths to emit one type, found " ++ @typeName(T) ++ " and " ++ @typeName(U));
                T = U;
            }
            return T;
        }

        pub fn run(env: anytype, up: anytype, out: anytype) !void {
            const In = @TypeOf(up.*).Item;
            const T = Output(In, @TypeOf(env.*));
            const Out = @TypeOf(out);
            const Joined = struct {
                down: Out,
                demand: void = {},
                pub fn stopped(j: @This()) bool {
                    return T != void and j.down.stopped();
                }
                pub fn push(j: @This(), step: Step(T)) void {
                    if (step == .item) j.down.push(step);
                }
            };
            const Shared = if (parallel) workers.Join(children.len) else void;
            const Paths = struct {
                source: @TypeOf(up),
                down: Out,
                join: if (parallel) *Shared else void,

                // Connect each path to its own input. Once all inputs are
                // ready, run the single source that pushes into them.
                fn connect(p: @This(), inner: anytype, inputs: anytype) !void {
                    if (inputs.len == children.len) return p.run(inner, inputs);
                    const i = children.len - inputs.len - 1;
                    const Feed = struct {
                        pub const Item = In;
                        group: @TypeOf(p),
                        rest: @TypeOf(inputs),

                        pub fn run(feed: @This(), e: anytype, input: anytype) !void {
                            return feed.group.connect(e, .{input} ++ feed.rest);
                        }
                    };
                    const feed = Feed{ .group = p, .rest = inputs };
                    const dest = if (parallel) p.join.path(T, i, p.down) else Joined{ .down = p.down };
                    return children[i].implementation.run(inner, &feed, dest);
                }

                fn run(p: @This(), inner: anytype, inputs: anytype) !void {
                    const Input = struct {
                        paths: @TypeOf(inputs),
                        down: Out,
                        env: @TypeOf(inner),
                        ended: bool = false,
                        demand: @TypeOf(out.demand),

                        fn allStopped(o: *const @This()) bool {
                            if (parallel) return false;
                            inline for (o.paths) |input| if (!input.stopped()) return false;
                            return true;
                        }
                        pub fn stopped(o: *const @This()) bool {
                            return o.ended or (!parallel and T != void and o.down.stopped());
                        }
                        pub inline fn push(o: *@This(), step: Step(In)) void {
                            if (o.stopped()) return;
                            var matched = false;
                            inline for (paths, o.paths) |case, input| {
                                var send = true;
                                if (mode == .route and step == .item) {
                                    send = !matched and (@TypeOf(case.predicate) == @TypeOf(null) or o.env.call(case.predicate, .{step.item}));
                                    if (send) matched = true;
                                }
                                if (send and !input.stopped()) {
                                    input.push(step);
                                    if (!parallel and o.stopped()) return;
                                }
                                if (parallel and input.stopped() and !input.demand.done.isSet()) input.demand.stop();
                            }
                            if (step != .end and !o.allStopped()) return;
                            o.ended = true;
                            if (!parallel and T != void) o.down.push(.end);
                        }
                    };
                    var input = Input{
                        .paths = inputs,
                        .down = p.down,
                        .env = inner,
                        .demand = if (parallel) p.join.connect(inputs) else p.down.demand,
                    };
                    input.ended = input.allStopped();
                    return p.source.run(inner, &input);
                }
            };
            var demand = if (parallel) workers.Demand{ .io = out.demand.io } else {};
            var shared = if (parallel) Shared.init(&demand) else {};
            if (parallel) out.demand.upstream = &shared.paths;
            defer if (parallel) out.demand.stop();
            const group = Paths{ .source = up, .down = out, .join = if (parallel) &shared else {} };
            try group.connect(env, .{});
            if (parallel and T != void and !out.stopped()) out.push(.end);
        }
    });
    return p.withMetadata("name", @tagName(mode));
}
