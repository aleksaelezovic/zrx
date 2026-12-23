//! The end travels through push. The root supplies it only on normal return.
const std = @import("std");
const z = @import("zrx");
const support = @import("support.zig");
const Log = support.Log;
const fold = z.fold(0, support.add);

const Input = struct {
    pub const Item = u32;
    items: []const u32,
    explicit_end: bool,

    pub fn run(src: @This(), out: anytype) !void {
        for (src.items) |v| {
            if (out.stopped()) return;
            out.push(.{ .item = v });
        }
        if (src.explicit_end) out.push(.end);
    }
};
const Ends = struct { count: usize = 0 };
const record: z.Pipe = .init(.{ .output = void, .push = struct {
    fn push(_: *void, input: z.Step(u32), env: anytype, _: anytype) void {
        switch (input) {
            .item => |v| support.store(env.get(*Log), v),
            .end => env.get(*Ends).count += 1,
        }
    }
}.push });

fn check(comptime p: z.Pipe, input: []const u32, explicit_end: bool, want: []const u32) !void {
    var log: Log = .{};
    var ends: Ends = .{};
    try p.run(Input{ .items = input, .explicit_end = explicit_end }, .{ &log, &ends });
    try log.expect(want);
    try std.testing.expectEqual(1, ends.count);
}

test "an explicit or implicit end completes once through map, filter, take and fold" {
    const p = z.pipe(.{ z.map(support.pass), z.filter(support.even), z.take(2), fold, record });
    for ([_]bool{ true, false }) |last| {
        try check(p, &.{}, last, &.{0});
        try check(p, &.{3}, last, &.{0});
        try check(p, &.{ 2, 3 }, last, &.{2});
        try check(p, &.{ 2, 4 }, last, &.{6});
        try check(p, &.{ 2, 4, 6 }, last, &.{6});
    }
}

test "branch sends all items before flushing each child" {
    const p = z.pipe(.{ z.branch(.{ fold, z.map(support.pass) }), record });
    try check(p, &.{ 1, 2 }, true, &.{ 1, 2, 3 });
    try check(p, &.{ 1, 2 }, false, &.{ 1, 2, 3 });
}

test "route forwards the last item to the first match and ends unmatched paths" {
    const p = z.pipe(.{ z.route(.{ z.when(support.even, fold), z.otherwise(z.map(support.pass)) }), record });
    try check(p, &.{ 2, 4, 1 }, true, &.{ 1, 6 });
    try check(p, &.{ 2, 4, 1 }, false, &.{ 1, 6 });
    try check(p, &.{ 1, 2 }, true, &.{ 1, 2 });
    const no_match = z.pipe(.{ z.route(.{z.when(support.even, fold)}), record });
    try check(no_match, &.{1}, true, &.{0});
}

test "nested paths can close early and the last open child can be a sink" {
    const p = z.pipe(.{ z.branch(.{
        .{ z.take(1), fold },
        z.branch(.{ .{ z.take(2), fold }, z.drain() }),
    }), record });
    for ([_]bool{ true, false }) |last| {
        try check(p, &.{ 1, 2, 3 }, last, &.{ 1, 3 });
        try check(p, &.{}, last, &.{ 0, 0 });
    }
}

test "a source cannot reopen a completed pipe" {
    const H = struct {
        fn emit(out: anytype) !void {
            out.push(.{ .item = 4 });
            out.push(.end);
            try std.testing.expect(out.stopped());
            out.push(.{ .item = 7 });
            out.push(.end);
        }
    };
    var log: Log = .{};
    var ends: Ends = .{};
    try z.pipe(.{ fold, record }).run(z.fromProducer(u32, H.emit), .{ &log, &ends });
    try log.expect(&.{4});
    try std.testing.expectEqual(1, ends.count);
}

test "the source output refuses a second item after take stops" {
    const H = struct {
        fn emit(out: anytype) !void {
            out.push(.{ .item = 1 });
            try std.testing.expect(out.stopped());
            out.push(.{ .item = 2 });
            try std.testing.expect(out.stopped());
        }
    };
    var log: Log = .{};
    try z.pipe(.{ z.take(1), z.forEach(support.store) }).run(z.fromProducer(u32, H.emit), .{&log});
    try log.expect(&.{1});
}

test "late pushes after take cannot flush a fold twice" {
    const late: z.Pipe = .init(.{
        .push = struct {
            fn push(_: *void, input: z.Step(u32), _: anytype, out: anytype) void {
                out.push(input);
                std.debug.assert(out.stopped());
                out.push(.{ .item = 2 });
                out.push(.end);
            }
        }.push,
    });
    try check(z.pipe(.{ late, z.take(1), fold, record }), &.{1}, false, &.{1});
    try check(z.pipe(.{ late, z.take(0), fold, record }), &.{1}, false, &.{0});
}

test "flatten propagates the end of a final empty or nonempty slice" {
    const H = struct {
        fn emit(last: []const u32, out: anytype) !void {
            out.push(.{ .item = last });
            out.push(.end);
        }
    };
    var log: Log = .{};
    const p = z.pipe(.{ z.flatten(), fold, z.forEach(support.store) });
    const src = z.fromProducer([]const u32, H.emit);
    try p.run(src, .{ &log, @as([]const u32, &.{ 2, 4 }) });
    try p.run(src, .{ &log, @as([]const u32, &.{}) });
    try log.expect(&.{ 6, 0 });
}

test "failed sources release the original seed without emitting a partial fold" {
    const H = struct {
        fn emit(out: anytype) !void {
            out.push(.{ .item = 3 });
            return error.ReadFailed;
        }
        fn start() u32 {
            return 0;
        }
        fn release(log: *Log, total: *u32) void {
            support.store(log, total.* + 100);
        }
    };
    var log: Log = .{};
    const p = z.pipe(.{ z.fold(u32, support.add), z.forEach(support.store) });
    try std.testing.expectError(error.ReadFailed, p.run(z.fromProducer(u32, H.emit), .{ &log, z.resource(u32, H.start, H.release) }));
    try log.expect(&.{100});
}

test "injected cancellation interrupts the next push without flushing" {
    const H = struct {
        fn cancel(io: std.Io, token: *z.Cancellation, _: u32) void {
            token.cancel(io);
        }
    };
    var token: z.Cancellation = .{};
    var log: Log = .{};
    const p = z.pipe(.{ z.tap(H.cancel), fold, z.forEach(support.store) });
    try std.testing.expectError(error.Canceled, p.run(z.fromSlice(&[_]u32{1}), .{ std.testing.io, &token, &log }));
    try std.testing.expect(token.isCanceled());
    try log.expect(&.{});
}

test "ending a path or run leaves the caller's token available to other consumers" {
    var token: z.Cancellation = .{};
    var log: Log = .{};
    const p = z.pipe(.{ z.branch(.{ z.take(1), z.take(2) }), fold, z.forEach(support.store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{ &token, &log });
    try p.run(z.fromSlice(&[_]u32{ 4, 5, 6 }), .{ &token, &log });
    try log.expect(&.{ 4, 13 });
    try std.testing.expect(!token.isCanceled());
}

test "cancellation during the final push is visible even without another push" {
    const H = struct {
        fn cancel(token: *z.Cancellation, _: u32) void {
            token.cancel(std.testing.io);
        }
    };
    var token: z.Cancellation = .{};
    const p = z.pipe(.{ z.take(1), z.forEach(H.cancel) });
    try std.testing.expectError(error.Canceled, p.run(z.fromSlice(&[_]u32{1}), .{&token}));
}

test "a source failure after the last push survives cancellation" {
    const H = struct {
        fn emit(token: *z.Cancellation, out: anytype) !void {
            out.push(.{ .item = 1 });
            try std.testing.expect(out.stopped());
            token.cancel(std.testing.io);
            return error.WriteFailed;
        }
    };
    var token: z.Cancellation = .{};
    const p = z.pipe(.{ z.take(1), z.drain() });
    try std.testing.expectError(error.WriteFailed, p.run(z.fromProducer(u32, H.emit), .{&token}));
}

test "a caller can wake a waiting source from outside run" {
    const H = struct {
        fn emit(io: std.Io, token: *z.Cancellation, ready: *std.Io.Event, _: anytype) !void {
            ready.set(io);
            try token.wait(io);
            return error.UnexpectedNormalStop;
        }
        fn run(ready: *std.Io.Event, token: *z.Cancellation) !void {
            try z.drain().run(z.fromProducer(u32, emit), .{ std.testing.io, ready, token });
        }
    };
    const io = std.testing.io;
    var ready: std.Io.Event = .unset;
    var token: z.Cancellation = .{};
    var running = try io.concurrent(H.run, .{ &ready, &token });
    defer running.cancel(io) catch {};
    try ready.wait(io);
    token.cancel(io);
    try std.testing.expectError(error.Canceled, running.await(io));
}

test "an already canceled run never starts its source" {
    const H = struct {
        fn emit(_: anytype) !void {
            return error.UnexpectedStart;
        }
    };
    var token: z.Cancellation = .{};
    token.cancel(std.testing.io);
    try std.testing.expectError(error.Canceled, z.drain().run(z.fromProducer(u32, H.emit), .{&token}));
}

test "a skipped item never reaches the next step" {
    const inspect: z.Pipe = .step(.{ .step = struct {
        fn step(_: *void, item: u32, _: anytype) ?u32 {
            std.debug.assert(item == 2);
            return item;
        }
    }.step });
    try check(z.pipe(.{ z.skip(1), inspect, record }), &.{ 1, 2 }, false, &.{2});
}

test "null source values are items, including when mapped through branches" {
    const H = struct {
        fn identity(value: ?u32) ?u32 {
            return value;
        }
        fn unwrap(value: ?u32) u32 {
            return value orelse 40;
        }
    };
    var log: Log = .{};
    const p = z.pipe(.{ z.branch(.{z.map(H.identity)}), z.map(H.unwrap), z.forEach(support.store) });
    try p.run(z.fromSlice(&[_]?u32{ null, 2 }), .{&log});
    try log.expect(&.{ 40, 2 });
}
