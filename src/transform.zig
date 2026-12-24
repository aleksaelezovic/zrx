//! A transform owns one handler per occurrence per run. The handler sees
//! items. The connection delivers the result and handles normal completion.
const std = @import("std");
const sources = @import("source.zig");
const core = @import("pipe.zig");
const di = @import("di.zig");
const types = @import("utils.zig");
const Pipe = core.Pipe;
const Step = core.Step;

pub fn Emit(T: type) type {
    return Emission(T, []const T);
}

// A slice already borrows its elements. An array must travel by value until
// the last push: a slice of the handler's local copy would dangle.
pub fn Many(Items: type) type {
    return Emission(types.element(Items), Items);
}

fn Emission(T: type, Items: type) type {
    return union(enum) {
        pub const Item = T;
        skip,
        one: T,
        many: Items,
        last: T,
        stop,
    };
}

/// apply returns Emit(T) or void. init can read dependencies and finish
/// can emit a final value. A handler that can stop early exposes stopped()
/// from its own state so other stages need no extra flag.
pub fn transform(H: type) Pipe {
    return .{ .implementation = Linear(H, .apply) };
}

/// The public push contract can emit directly, including its own end.
pub fn custom(Op: type) Pipe {
    return .{ .implementation = Linear(Op, .push) };
}

fn Linear(H: type, comptime mode: enum { apply, push }) type {
    const initial = if (mode == .push and @hasDecl(H, "initial")) H.initial else {};
    const State = if (mode == .apply) H else types.State(initial);
    return struct {
        pub const parallel = false;

        pub fn Output(In: type, Env: type) type {
            if (mode == .push) return if (@hasDecl(H, "Output")) H.Output(In, Env) else In;
            const R = di.Output(H.apply, &.{ *H, *const Env, In });
            return if (R == void) void else R.Item;
        }

        fn init(env: anytype) State {
            if (mode == .apply) return if (@hasDecl(H, "init")) H.init(env) else .{};
            return if (@TypeOf(initial) == type) env.get(initial) else initial;
        }

        pub fn run(env: anytype, up: anytype, out: anytype) !void {
            const Up = @TypeOf(up.*);
            // Only the original slice can be replaced by a view. Release
            // still sees the acquired source, and no earlier call is elided.
            if (mode == .apply and @hasDecl(H, "slice") and Up == core.SourceRun(sources.Slice(Up.Item))) {
                var view = sources.fromSlice(H.slice(up.src.items));
                return (Up{ .src = &view }).run(env, out);
            }
            const Input = Context(Up.Item, @TypeOf(env), @TypeOf(out), @TypeOf(out.demand));
            var input = Input{
                .state = init(env),
                .env = env,
                .down = out,
                .demand = out.demand,
            };
            return up.run(env, &input);
        }

        // Direct Pipe.push calls use the public state type. The transform
        // wraps a bare seed or counter in a handler only for the call.
        const fields = if (mode == .apply) @typeInfo(H).@"struct".field_names else &.{};
        const Raw = if (mode == .push) State else switch (fields.len) {
            0 => void,
            1 => @FieldType(H, fields[0]),
            else => H,
        };

        fn wrap(value: Raw) State {
            if (State == Raw) return value;
            if (fields.len == 0) return .{};
            var handler: H = undefined;
            @field(handler, fields[0]) = value;
            return handler;
        }

        pub fn stopped(state: *const Raw) bool {
            if (!@hasDecl(H, "stopped")) return false;
            return if (Raw == State) H.stopped(state) else H.stopped(&wrap(state.*));
        }

        pub fn push(state: *Raw, input: anytype, env: anytype, out: anytype) void {
            if (mode == .push and @hasDecl(H, "callback")) return H.callback(state, input, env, out);
            const Input = Context(@TypeOf(input).Item, @TypeOf(env), @TypeOf(out), void);
            var ctx = Input{ .state = wrap(state.*), .env = env, .down = out, .demand = {} };
            if (mode == .push) H.push(&ctx, input) else ctx.push(input);
            if (Raw == State) {
                state.* = ctx.state;
            } else if (fields.len == 1) {
                state.* = @field(ctx.state, fields[0]);
            }
        }

        fn Context(In: type, Env: type, Out: type, Demand: type) type {
            const T = Output(In, @typeInfo(Env).pointer.child);
            return struct {
                state: State,
                env: Env,
                down: Out,
                demand: Demand,

                // A direct Pipe.push receiver may implement just push.
                fn downStopped(ctx: *@This()) bool {
                    if (comptime std.meta.hasMethod(Out, "stopped")) return ctx.down.stopped();
                    return false;
                }

                pub fn stopped(ctx: *@This()) bool {
                    return (@hasDecl(H, "stopped") and H.stopped(&ctx.state)) or ctx.downStopped();
                }

                pub fn push(ctx: *@This(), step: Step(In)) void {
                    if (Demand != void and step == .end) ctx.demand.stop();
                    if (ctx.stopped()) return;
                    if (mode == .push) return H.push(ctx, step);
                    switch (step) {
                        .item => |item| ctx.deliver(ctx.state.apply(ctx.env, item), false),
                        .end => {
                            if (@hasDecl(H, "finish")) {
                                const final = ctx.state.finish();
                                if (@TypeOf(final) != void) return ctx.deliver(final, true);
                            }
                            if (T != void and !ctx.downStopped()) ctx.emit(.end);
                        },
                    }
                }

                fn deliver(ctx: *@This(), result: anytype, comptime end: bool) void {
                    if (T == void) return;
                    switch (result) {
                        .skip, .stop => {},
                        .one, .last => |x| ctx.emit(.{ .item = x }),
                        .many => |xs| for (xs) |x| {
                            if (ctx.downStopped()) break;
                            ctx.emit(.{ .item = x });
                        },
                    }
                    if ((end or result == .stop or result == .last) and !ctx.downStopped()) ctx.emit(.end);
                }

                pub fn emit(ctx: *@This(), step: Step(T)) void {
                    ctx.down.push(step);
                }
            };
        }
    };
}
