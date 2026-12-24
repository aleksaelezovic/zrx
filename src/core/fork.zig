//! A single input feeds independent paths that may share an output.
const core = @import("../core.zig");
const composition = @import("pipe.zig");
const di = @import("di.zig");
const types = @import("check.zig");
const workers = @import("worker.zig");
const Pipe = core.Pipe;
const Step = core.Step;

pub fn fork(comptime mode: composition.Kind, comptime paths: anytype) Pipe {
    const children = comptime composition.pipes(paths, mode);
    const p: Pipe = .init(struct {
        pub const parallel = hasWorkers(&children);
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
                                    // A route has only one match. While that path stays
                                    // open there is no need to check the others.
                                    if (!parallel and mode == .route and step == .item and !input.stopped()) return;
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

fn hasWorkers(comptime children: []const Pipe) bool {
    for (children) |child| if (child.implementation.parallel) return true;
    return false;
}
