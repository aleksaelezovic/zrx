//! A single input feeds independent paths that may share an output.
const composition = @import("pipe.zig");
const di = @import("di.zig");
const check = @import("check.zig");
const workers = @import("worker.zig");
const Pipe = composition.Pipe;
const Step = composition.Step;

pub fn fork(comptime mode: composition.Kind, comptime paths: anytype) Pipe {
    const children = comptime composition.pipes(paths, mode);
    return Pipe.init(struct {
        pub const parallel = hasWorkers(&children);

        pub fn Output(In: type, Env: type) type {
            if (mode == .route and check.fallible(In) and @TypeOf(paths[paths.len - 1].predicate) != @TypeOf(null))
                @compileError("route needs otherwise to handle every error item");
            var T: type = void;
            for (paths, children) |path, child| {
                if (mode == .route and @TypeOf(path.predicate) != @TypeOf(null))
                    check.assertPredicate("when", di.Output(path.predicate, &.{In}));
                const U = child.implementation.Output(In, Env);
                if (U == void) continue;
                if (T != void and T != U)
                    @compileError(@tagName(mode) ++ " expects its paths to emit one type, found " ++
                        @typeName(T) ++ " and " ++ @typeName(U));
                T = U;
            }
            return T;
        }

        pub fn run(env: anytype, up: anytype, out: anytype) !void {
            const T = Output(@TypeOf(up.*).Item, @TypeOf(env.*));
            var demand = if (parallel) workers.Demand{ .io = out.demand.io } else {};
            var shared = if (parallel) workers.Join(children.len).init(&demand) else {};
            if (parallel) out.demand.upstream = &shared.paths;
            defer if (parallel) out.demand.stop();

            const group = .{ .source = up, .down = out, .join = if (parallel) &shared else {} };
            try connect(env, group, .{});
            if (parallel and T != void and !out.stopped()) out.push(.end);
        }

        // Each connected child supplies one input. Once all inputs are
        // ready, the original source can push into them.
        fn connect(env: anytype, group: anytype, inputs: anytype) !void {
            const In = @TypeOf(group.source.*).Item;
            const T = Output(In, @TypeOf(env.*));
            const Input = struct {
                pub const Item = In;
                group: @TypeOf(group),
                paths: @TypeOf(inputs),
                env: @TypeOf(env),
                ended: bool = false,
                demand: @TypeOf(group.down.demand),

                pub fn run(feed: *const @This(), deps: anytype, input: anytype) !void {
                    return connect(deps, feed.group, .{input} ++ feed.paths);
                }

                fn allStopped(feed: *const @This()) bool {
                    if (parallel) return false;
                    inline for (feed.paths) |input| if (!input.stopped()) return false;
                    return true;
                }

                pub fn stopped(feed: *const @This()) bool {
                    return feed.ended or (!parallel and T != void and feed.group.down.stopped());
                }

                pub inline fn push(feed: *@This(), step: Step(In)) void {
                    if (feed.stopped()) return;
                    const broadcast = mode == .branch or step == .end;
                    var matched = false;
                    inline for (paths, feed.paths) |case, input| {
                        const send = broadcast or (!matched and matches(case, feed.env, step.item));
                        if (send) matched = true;
                        if (send and !input.stopped()) {
                            input.push(step);
                            if (!parallel and feed.stopped()) return;
                            // A route has only one match. While that path stays
                            // open there is no need to check the others.
                            if (!parallel and !broadcast and !input.stopped()) return;
                        }
                        if (parallel and input.stopped() and !input.demand.done.isSet()) input.demand.stop();
                    }
                    if (step != .end and !feed.allStopped()) return;
                    feed.ended = true;
                    if (!parallel and T != void) feed.group.down.push(.end);
                }
            };
            var input = Input{
                .paths = inputs,
                .group = group,
                .env = env,
                .demand = group.down.demand,
            };
            if (inputs.len < children.len) {
                const i = children.len - inputs.len - 1;
                const dest = workers.path(T, group.join, i, group.down);
                return children[i].implementation.run(env, &input, dest);
            }
            if (parallel) input.demand = group.join.connect(inputs);
            input.ended = input.allStopped();
            return group.source.run(env, &input);
        }
    }).withMetadata("name", @tagName(mode));
}

fn matches(comptime case: anytype, env: anytype, item: anytype) bool {
    return @TypeOf(case.predicate) == @TypeOf(null) or env.call(case.predicate, .{item});
}

fn hasWorkers(comptime children: []const Pipe) bool {
    for (children) |child| if (child.implementation.parallel) return true;
    return false;
}
