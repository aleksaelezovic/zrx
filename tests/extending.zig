//! The contracts an operator and a source of a caller's own are written
//! against, with nothing but the public module.
const std = @import("std");
const z = @import("zrx");
const support = @import("support.zig");
const Log = support.Log;
const store = support.store;
const add = support.add;
const even = support.even;

/// Every `n`th item. Its setting is a value.
fn every(n: usize) z.Pipe(usize, Every, {}) {
    return .{ .settings = n };
}

fn Every(In: type, _: type, _: void) z.Meta {
    return .{ .name = "every", .Output = In, .State = struct {
        n: usize,
        seen: usize = 0,

        pub fn init(self: *@This(), n: usize, _: anytype) void {
            self.* = .{ .n = n };
        }

        pub fn push(self: *@This(), item: In, down: anytype) !z.Flow {
            self.seen += 1;
            if (self.seen % self.n != 0) return .more;
            return down.push(item);
        }
    } };
}

/// Pairs of neighbours, and the one left over when the input ends. It
/// takes a handler, which is given its dependencies.
fn pairwise(comptime f: anytype) z.Pipe(void, Pairwise, f) {
    return .{ .settings = {} };
}

fn Pairwise(In: type, _: type, comptime f: anytype) z.Meta {
    const Call = z.Bound(f, &.{ In, In });
    return .{ .name = "pairwise", .Output = Call.Output, .State = struct {
        call: Call,
        held: ?In = null,

        pub fn init(self: *@This(), _: void, env: anytype) void {
            self.* = .{ .call = .init(env) };
        }

        pub fn push(self: *@This(), item: In, down: anytype) !z.Flow {
            const first = self.held orelse {
                self.held = item;
                return .more;
            };
            self.held = null;
            return down.push(try self.call.call(.{ first, item }));
        }

        pub fn finish(self: *@This(), down: anytype) !void {
            if (self.held) |last| _ = try down.push(try self.call.call(.{ last, last }));
            return down.finish();
        }
    } };
}

const Scale = struct { by: u32 };
fn scaledSum(scale: Scale, a: u32, b: u32) u32 {
    return (a + b) * scale.by;
}

/// Counts up from `first` until nobody wants more.
const Counter = struct {
    pub const Item = u32;
    first: u32,

    pub fn run(self: *const Counter, _: anytype, out: anytype) !void {
        var next = self.first;
        while (try out.push(next) == .more) next += 1;
    }
};

/// Passes every item on and, when its input has ended, pushes one more
/// and gives the handler what it was answered.
fn late(item: u32, comptime f: anytype) z.Pipe(u32, Late, f) {
    return .{ .settings = item };
}

fn Late(In: type, _: type, comptime f: anytype) z.Meta {
    const Call = z.Bound(f, &.{z.Flow});
    return .{ .name = "late", .Output = In, .State = struct {
        last: In,
        call: Call,

        pub fn init(self: *@This(), last: In, env: anytype) void {
            self.* = .{ .last = last, .call = .init(env) };
        }

        pub fn push(_: *@This(), item: In, down: anytype) !z.Flow {
            return down.push(item);
        }

        pub fn finish(self: *@This(), down: anytype) !void {
            try self.call.call(.{try down.push(self.last)});
            return down.finish();
        }
    } };
}

const Answer = struct { flow: ?z.Flow = null };
fn note(answer: *Answer, flow: z.Flow) void {
    answer.flow = flow;
}

fn below5(item: u32) bool {
    return item < 5;
}

test "a pipe that is done answers done to what is pushed after" {
    const one = z.take(1);
    inline for (.{
        z.pipe(.{one}),
        z.pipe(.{z.takeWhile(below5)}),
        z.pipe(.{ z.map(support.pass), one }),
        z.branch(.{ one, one }),
        z.branch(.{ one, .{ z.skip(1), one } }),
        z.pipe(.{ z.branch(.{ z.map(support.pass), z.map(support.pass) }), one }),
        z.route(.{z.otherwise(.{one})}),
        z.route(.{ z.when(even, .{one}), z.otherwise(.{one}) }),
        z.pipe(.{ z.route(.{ z.when(even, .{z.map(support.pass)}), z.otherwise(.{z.map(support.pass)}) }), one }),
    }) |done| {
        var log: Log = .{};
        var answer: Answer = .{};
        const p = z.pipe(.{ late(3, note), done, z.forEach(store) });
        try p.run(z.fromSlice(&[_]u32{ 1, 2, 9, 3 }), .{ &log, &answer });
        try std.testing.expectEqual(z.Flow.done, answer.flow.?);
    }
}

test "an operator of a caller's own is a pipe like any other" {
    var log: Log = .{};
    const p = z.pipe(.{ every(2), pairwise(scaledSum), z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4, 5, 6 }), .{ &log, Scale{ .by = 10 } });
    try log.expect(&.{ 60, 120 });
}

test "it composes with the others, in a path and behind a queue" {
    var log: Log = .{};
    const p = z.pipe(.{
        z.branch(.{
            z.queue(2, .{ every(3), pairwise(scaledSum) }),
            .{ z.filter(even), every(2) },
        }),
        z.fold(@as(u32, 0), add),
        z.forEach(store),
    });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4, 5, 6 }), .{ &log, Scale{ .by = 1 }, std.testing.io });
    try log.expect(&.{9 + 4});
}

test "a source of a caller's own runs until it is answered done" {
    var log: Log = .{};
    try z.pipe(.{ z.take(3), z.forEach(store) }).run(Counter{ .first = 5 }, .{&log});
    try log.expect(&.{ 5, 6, 7 });
}

test "a description says what a pipe is, once it knows its input" {
    const p = z.pipe(.{ every(2), z.fold(@as(u64, 0), wide) });
    const meta = comptime @TypeOf(p).meta(u32);
    try std.testing.expectEqualStrings("pipe", meta.name);
    try std.testing.expect(meta.Output == u64);
    try std.testing.expect(!meta.spawns);
    try std.testing.expect(comptime @TypeOf(z.queue(1, p)).meta(u32).spawns);
    try std.testing.expectEqualStrings("every", comptime @TypeOf(every(2)).meta(u8).name);
    try std.testing.expect(comptime @TypeOf(z.forEach(store)).meta(u32).Output == z.End);
}
fn wide(sum: u64, item: u32) u64 {
    return sum + item;
}
