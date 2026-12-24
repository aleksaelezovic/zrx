//! A transform gives each occurrence its own state on each run.
//! The handler sees items. The connection forwards the result and ends the stream.
const std = @import("std");
const sources = @import("source.zig");
const composition = @import("pipe.zig");
const check = @import("check.zig");
const di = @import("di.zig");
const Pipe = composition.Pipe;
const Step = composition.Step;

pub fn Emit(T: type) type {
    return Many([]const T);
}

// An array travels by value until the last push. A slice of the handler's
// local copy would dangle.
pub fn Many(Items: type) type {
    return union(enum) {
        pub const Item = check.element(Items);
        skip,
        one: Item,
        many: Items,
    };
}

/// apply(state, env, item) returns Emit(T) or void. An initial type asks for
/// a dependency. A handler can declare a closed state to end the stream early.
pub fn transform(H: type) Pipe {
    return .{ .implementation = Stage(H, .apply) };
}

fn Stage(H: type, comptime protocol: enum { apply, push }) type {
    const initial = if (@hasDecl(H, "initial")) H.initial else {};
    const State = di.State(initial);
    return struct {
        const Self = @This();
        pub const parallel = false;

        pub fn Output(In: type, Env: type) type {
            if (@hasDecl(H, "Output")) return H.Output(In, Env);
            if (protocol == .push) return In;
            const R = di.Output(H.apply, &.{ *State, *const Env, In });
            return if (R == void) void else R.Item;
        }

        pub inline fn run(env: anytype, up: anytype, out: anytype) !void {
            const Up = @TypeOf(up.*);
            // Only the original slice can be replaced by a view. Release
            // still sees the acquired source, and no earlier call is elided.
            const has_view = protocol == .apply and @hasDecl(H, "slice");
            if (has_view and Up == sources.SourceRun(sources.Slice(Up.Item))) {
                var view = sources.fromSlice(H.slice(up.src.items));
                return (Up{ .src = &view }).run(env, out);
            }
            var input = Context(Up.Item, @TypeOf(env), @TypeOf(out), @TypeOf(out.demand)){
                .state = if (@TypeOf(initial) == type) env.get(initial) else initial,
                .env = env,
                .down = out,
                .demand = out.demand,
            };
            return up.run(env, &input);
        }

        pub fn stopped(state: *const State) bool {
            if (protocol == .push) return @hasDecl(H, "stopped") and H.stopped(state);
            return @hasDecl(H, "closed") and state.* == H.closed;
        }

        // A direct push borrows state from the caller and has no demand signal.
        pub fn push(state: *State, input: anytype, env: anytype, out: anytype) void {
            if (protocol == .push and @hasDecl(H, "callback")) return H.callback(state, input, env, out);
            const Input = Context(@TypeOf(input).Item, @TypeOf(env), @TypeOf(out), void);
            var ctx = Input{ .state = state.*, .env = env, .down = out, .demand = {} };
            if (protocol == .push) H.push(&ctx, input) else ctx.push(input);
            state.* = ctx.state;
        }

        fn Context(In: type, EnvPtr: type, Out: type, Demand: type) type {
            const T = Output(In, @typeInfo(EnvPtr).pointer.child);
            return struct {
                state: State,
                env: EnvPtr,
                down: Out,
                demand: Demand,

                // A direct Pipe.push receiver may implement just push.
                fn downStopped(ctx: *@This()) bool {
                    return (comptime std.meta.hasMethod(Out, "stopped")) and ctx.down.stopped();
                }

                pub fn stopped(ctx: *@This()) bool {
                    return Self.stopped(&ctx.state) or ctx.downStopped();
                }

                pub fn push(ctx: *@This(), step: Step(In)) void {
                    if (Demand != void and step == .end) ctx.demand.stop();
                    if (ctx.stopped()) return;
                    if (protocol == .push) return H.push(ctx, step);

                    if (step == .item) {
                        ctx.deliver(H.apply(&ctx.state, ctx.env, step.item));
                        if (!Self.stopped(&ctx.state)) return;
                    } else {
                        if (@hasDecl(H, "closed")) ctx.state = H.closed;
                        if (@hasDecl(H, "finish")) ctx.deliver(H.finish(&ctx.state));
                    }
                    if (T != void and !ctx.downStopped()) ctx.emit(.end);
                }

                fn deliver(ctx: *@This(), result: anytype) void {
                    if (T == void) return;
                    switch (result) {
                        .skip => {},
                        .one => |x| ctx.emit(.{ .item = x }),
                        .many => |xs| for (xs) |x| {
                            if (ctx.downStopped()) break;
                            ctx.emit(.{ .item = x });
                        },
                    }
                }

                pub fn emit(ctx: *@This(), step: Step(T)) void {
                    ctx.down.push(step);
                }
            };
        }
    };
}

/// Declare push(ctx, step) and forward .end once. An optional initial
/// value is local to a run. A type asks for its seed through DI.
pub fn init(comptime config: anytype) Pipe {
    const Op = if (@TypeOf(config) == type) config else Callback(config);
    return .{ .implementation = if (@hasDecl(Op, "run")) Op else Stage(Op, .push) };
}

/// A step receives only items. Return ?T to emit or skip, or void for a sink.
pub fn fromStep(comptime config: anytype) Pipe {
    return transform(struct {
        pub const initial = if (@hasField(@TypeOf(config), "state")) config.state else {};
        const State = di.State(initial);

        fn Result(In: type, Env: type) type {
            check.assertHandled(In, check.parameter(config.step, 2));
            const R = di.Output(config.step, &.{ *State, In, Env });
            if (R == void) return void;
            if (@typeInfo(R) != .optional) @compileError("step expects ?T or void");
            const T = @typeInfo(R).optional.child;
            if (T == void) @compileError("a step sink must return void");
            return Emit(T);
        }

        pub fn apply(state: *State, env: anytype, item: anytype) Result(@TypeOf(item), @TypeOf(env)) {
            const result = env.invoke(.always_inline, config.step, .{ state, item, env });
            if (@TypeOf(result) == void) return;
            return if (result) |v| .{ .one = v } else .skip;
        }
    });
}

// Direct pushes pass the caller's state pointer straight to the callback.
fn Callback(comptime config: anytype) type {
    const C = @TypeOf(config);
    return struct {
        pub const initial = if (@hasField(C, "state")) config.state else {};

        pub fn Output(In: type, Env: type) type {
            if (!@hasField(C, "output") or @TypeOf(config.output) == @TypeOf(null)) return In;
            if (@TypeOf(config.output) != type) return config.output(In, Env);
            if (config.output != In and check.fallible(In) and check.parameter(config.push, 3) != Step(In))
                check.assertHandled(In, null);
            return config.output;
        }

        pub fn push(ctx: anytype, step: anytype) void {
            callback(&ctx.state, step, ctx.env, ctx.down);
        }

        pub fn callback(state: anytype, step: anytype, env: anytype, down: anytype) void {
            const T = Output(@TypeOf(step).Item, @TypeOf(env.*));
            const result = env.invoke(.always_inline, config.push, .{ state, step, env, if (T == void) {} else down });
            if (@TypeOf(result) != void) @compileError("push must return void: emit a typed error item instead");
        }

        pub fn stopped(state: anytype) bool {
            return @hasField(C, "stopped") and @TypeOf(config.stopped) != @TypeOf(null) and config.stopped(state);
        }
    };
}
