const std = @import("std");
const z = @import("zrx");
const expect = std.testing.expect;
const eq = std.testing.expectEqual;

const Log = struct {
    acquired: usize = 0,
    released: usize = 0,
    finished: [2]bool = .{ false, false },
    seen_at_release: [2]bool = .{ false, false },
    canceled: bool = false,
    received: [2]usize = .{ 0, 0 },
    terminated: bool = false,
};

const Shared = struct {
    log: *Log,
    io: std.Io,
    ready: [2]std.Io.Event = .{ .unset, .unset },
    blocked: std.Io.Event = .unset,

    fn acquire(log: *Log, io: std.Io) Shared {
        log.acquired += 1;
        return .{ .log = log, .io = io };
    }

    fn release(self: *Shared) void {
        self.log.released += 1;
        self.log.seen_at_release = self.log.finished;
    }
};

fn source(comptime i: usize) type {
    return z.stream(struct {
        const Self = @This();
        pub const Output = usize;
        shared: *Shared,

        pub fn push(self: *Self, _: void, dest: anytype) z.Flow {
            const s = self.shared;
            s.ready[i].set(s.io);
            s.ready[1 - i].wait(s.io) catch {
                if (i == 0) s.log.canceled = true;
                return .done;
            };
            return dest.push(i);
        }
    });
}

fn sink(comptime i: usize) type {
    return z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        shared: *Shared,
        count: usize = 0,

        pub fn push(self: *Self, item: usize, _: void) z.Flow {
            std.debug.assert(item == i);
            self.count += 1;
            return .done;
        }

        pub fn finish(self: *Self, _: void) void {
            const log = self.shared.log;
            log.received[i] = self.count;
            log.finished[i] = true;
        }
    });
}

const reports = z.app(.{z.pipe(.{ source(0), sink(0) })});
const audit = z.app(.{z.pipe(.{ source(1), sink(1) })});
const common = z.resources(.{ z.input(std.Io), z.input(*Log), z.resource(Shared.acquire, Shared.release) });
const service = z.app(.{ common, reports, audit });

test "both source tasks rendezvous while one shared resource is alive" {
    var log: Log = .{};
    try service.run(.{ std.testing.io, &log });
    try eq(1, log.acquired);
    try eq(1, log.released);
    try eq([2]bool{ true, true }, log.seen_at_release);
    try expect(!log.canceled);
    try eq([2]usize{ 1, 1 }, log.received);
}

test "terminate on an application error stops only that pipeline" {
    const producer = z.stream(struct {
        const Self = @This();
        pub const Output = error{Failed}!void;
        shared: *Shared,
        pub fn push(self: *Self, _: void, dest: anytype) z.Flow {
            const s = self.shared;
            const answer = dest.push(error.Failed);
            s.log.terminated = answer == .done;
            s.blocked.set(s.io);
            return answer;
        }
    });
    const sibling = z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        shared: *Shared,
        pub fn push(self: *Self, _: void, _: void) z.Flow {
            const s = self.shared;
            s.blocked.wait(s.io) catch {
                s.log.canceled = true;
                return .done;
            };
            s.log.finished[1] = true;
            return .done;
        }
    });
    const pair = z.app(.{ common, z.pipe(.{ producer, z.terminate() }), sibling });
    var log: Log = .{};
    try pair.run(.{ std.testing.io, &log });
    try expect(log.terminated);
    try expect(!log.canceled);
    try expect(log.seen_at_release[1]);
    try eq(1, log.released);
}

test "a scheduler refusing the first task returns a startup error after release" {
    var backend: std.Io.Threaded = .init(std.testing.allocator, .{ .concurrent_limit = .nothing });
    defer backend.deinit();
    var log: Log = .{};
    try std.testing.expectError(error.ConcurrencyUnavailable, service.run(.{ backend.io(), &log }));
    try eq(1, log.acquired);
    try eq(1, log.released);
    try eq([2]bool{ false, false }, log.seen_at_release);
}

test "partial launch cancels the first blocked task and joins before release" {
    var backend: std.Io.Threaded = .init(std.testing.allocator, .{ .concurrent_limit = .limited(1) });
    defer backend.deinit();
    var log: Log = .{};
    try std.testing.expectError(error.ConcurrencyUnavailable, service.run(.{ backend.io(), &log }));
    try eq(1, log.acquired);
    try eq(1, log.released);
    try expect(log.canceled);
    try eq([2]bool{ true, false }, log.seen_at_release);
}

test "independent single-stream apps can declare distinct inputs" {
    const A = struct { n: usize = 0 };
    const B = struct { n: usize = 0 };
    const count = struct {
        fn make(T: type) type {
            return z.app(.{ z.input(*T), z.stream(struct {
                const Self = @This();
                pub const Output = z.End;
                tally: *T,
                pub fn push(self: *Self, _: void, _: void) z.Flow {
                    self.tally.n += 1;
                    return .done;
                }
            }) });
        }
    }.make;
    const a = count(A);
    const b = count(B);
    const both = z.app(.{ z.input(std.Io), a, b });
    var x: A = .{};
    var y: B = .{};
    try a.run(.{&x});
    try b.run(.{&y});
    try both.run(.{ &x, std.testing.io, &y });
    try eq(2, x.n);
    try eq(2, y.n);
}

const Cancellation = struct {
    entered: [2]std.Io.Event = .{ .unset, .unset },
    log: Log = .{},

    fn wait(comptime index: usize) type {
        return z.stream(struct {
            const Self = @This();
            pub const Output = z.End;
            shared: *Shared,
            state: *Cancellation,

            pub fn push(self: *Self, _: void, _: void) z.Flow {
                const io = self.shared.io;
                self.state.entered[index].set(io);
                self.shared.blocked.wait(io) catch return .done;
                unreachable;
            }

            pub fn finish(self: *Self, _: void) void {
                self.shared.log.finished[index] = true;
            }
        });
    }

    fn run(self: *Cancellation, io: std.Io) !void {
        const job = z.app(.{ common, z.input(*Cancellation), wait(0), wait(1) });
        try job.run(.{ io, self, &self.log });
    }
};

test "caller cancellation joins both live pipelines before release" {
    const io = std.testing.io;
    var state: Cancellation = .{};
    var caller = try io.concurrent(Cancellation.run, .{ &state, io });
    defer caller.cancel(io) catch {};
    for (&state.entered) |*event| try event.wait(io);
    try std.testing.expectError(error.Canceled, caller.cancel(io));
    try eq(1, state.log.released);
    try eq([2]bool{ true, true }, state.log.seen_at_release);
}

test "one common Io launches the group and a child uses its scoped Io" {
    const Child = struct {
        const Self = @This();
        io: std.Io,
        seen: bool = false,

        fn backend(self: *Self) std.Io {
            return self.io;
        }
    };
    const idle = z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        pub fn push(_: *Self, _: void, _: void) z.Flow {
            return .done;
        }
    });
    const check = z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        io: std.Io,
        child: *Child,
        pub fn push(self: *Self, _: void, _: void) z.Flow {
            self.child.seen = self.io.userdata == self.child.io.userdata and
                self.io.vtable == self.child.io.vtable;
            return .done;
        }
    });
    // This backend cannot launch tasks. The parent still runs the child.
    var backend: std.Io.Threaded = .init(std.testing.allocator, .{ .concurrent_limit = .nothing });
    defer backend.deinit();
    var child: Child = .{ .io = backend.io() };
    const worker = z.app(.{ z.input(*Child), z.resource(Child.backend, null), check });
    try z.app(.{ z.input(std.Io), worker, idle }).run(.{ std.testing.io, &child });
    try expect(child.seen);
}
