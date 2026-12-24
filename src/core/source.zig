//! A source declares Item and run(deps..., self, out). Return normally to end
//! the stream or push .end explicitly. Stop when out.stopped() is true.
const std = @import("std");
const Step = @import("../core.zig").Step;

pub fn fromSlice(items: anytype) Slice(std.meta.Elem(@TypeOf(items))) {
    return .{ .items = items };
}

pub fn Slice(T: type) type {
    return struct {
        pub const Item = T;
        items: []const T,

        pub fn run(self: *const @This(), out: anytype) !void {
            const items = self.items;
            var i: usize = 0;
            while (!out.stopped() and i < items.len) : (i += 1) {
                send(out, items[i]);
            }
        }

        // Let LLVM inline this call. A direct push in the loop adds a branch
        // for four map/filter pairs on Apple M1 Pro with Zig 0.17.0.
        fn send(out: anytype, item: T) void {
            out.push(.{ .item = item });
        }
    };
}

/// Leading parameters are dependencies. The last parameter is the output.
pub fn fromProducer(T: type, comptime f: anytype) Producer(T, f) {
    return .{};
}

pub fn Producer(T: type, comptime f: anytype) type {
    return struct {
        pub const Item = T;
        pub const run = f;
    };
}

fn produce(ptr: anytype, env: anytype, out: anytype) !void {
    const Source = @TypeOf(ptr.*);
    if (Source == Producer(Source.Item, Source.run)) return env.call(Source.run, .{out});
    const params = @typeInfo(@TypeOf(Source.run)).@"fn".param_types;
    if (params.len < 2) @compileError("source run expects self and out after any dependencies");
    const receiver = if (params[params.len - 2] == Source) ptr.* else ptr;
    try env.call(Source.run, .{ receiver, out });
}

// Only the original source triggers execution. Each pipe above it has
// already initialized its own state and connected its output.
pub fn SourceRun(Source: type) type {
    return struct {
        pub const Item = Source.Item;
        src: *Source,

        pub fn run(up: @This(), env: anytype, receiver: anytype) !void {
            const Env = @TypeOf(env.*);
            const parallel = @TypeOf(receiver.demand) != void;
            const Driver = struct {
                down: @TypeOf(receiver),
                env: *const Env,
                ended: bool = false,

                fn canceled(o: *const @This()) bool {
                    if (parallel) o.env.get(std.Io).checkCancel() catch {
                        o.env.get(std.Io).recancel();
                        return true;
                    };
                    if (comptime Env.has(*Cancellation)) return o.env.get(*Cancellation).isCanceled();
                    return false;
                }
                pub fn stopped(o: *const @This()) bool {
                    return o.ended or o.canceled() or (parallel and o.down.demand.done.isSet());
                }
                pub inline fn push(o: *@This(), input: Step(Item)) void {
                    // Slice.run checks stopped immediately before every item.
                    // User producers can push without polling, and .end is sent separately.
                    if (!parallel or Source != Slice(Item) or input == .end) {
                        if (o.ended or o.canceled()) return;
                        if (parallel and input == .item and o.down.demand.done.isSet()) return;
                    }
                    o.down.push(input);
                    o.ended = input == .end or o.down.stopped();
                }
                pub fn wait(o: *@This(), io: std.Io) !void {
                    if (o.stopped()) return;
                    if (parallel) return o.down.demand.done.wait(io);
                    if (comptime Env.has(*Cancellation)) return o.env.get(*Cancellation).wait(io);
                    @compileError("a waiting source needs a worker or cancellation token");
                }
            };
            var driver = Driver{ .down = receiver, .env = env };
            if (comptime parallel or Env.has(*Cancellation)) if (driver.canceled()) return error.Canceled;
            driver.ended = driver.down.stopped();
            try produce(up.src, env, &driver);
            if (comptime parallel or Env.has(*Cancellation)) if (driver.canceled()) return error.Canceled;
            driver.push(.end);
        }
    };
}

pub const Cancellation = struct {
    event: std.Io.Event = .unset,
    pub fn cancel(self: *Cancellation, io: std.Io) void {
        self.event.set(io);
    }
    pub fn isCanceled(self: *const Cancellation) bool {
        return self.event.isSet();
    }
    pub fn wait(self: *Cancellation, io: std.Io) std.Io.Cancelable!void {
        try self.event.wait(io);
        return error.Canceled;
    }
};
