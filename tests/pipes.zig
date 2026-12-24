//! What pipes do where they are pushed to, without a task.
const std = @import("std");
const z = @import("zrx");
const support = @import("support.zig");
const Log = support.Log;
const Count = support.Count;
const store = support.store;
const count = support.count;
const add = support.add;
const even = support.even;
const double = support.double;

fn below(limit: Limit, item: u32) bool {
    return item < limit.value;
}
const Limit = struct { value: u32 };

fn failOnThree(item: u32) error{Three}!u32 {
    if (item == 3) return error.Three;
    return item;
}

test "a tuple composes pipes in order" {
    var log: Log = .{};
    const p = z.pipe(.{ z.filter(even), z.map(double), z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4 }), .{&log});
    try log.expect(&.{ 4, 8 });
}

test "every operator is a pipe and runs alone when it is a sink" {
    var log: Log = .{};
    try z.forEach(store).run(z.fromSlice(&[_]u32{ 1, 2 }), .{&log});
    try log.expect(&.{ 1, 2 });
    try z.drain().run(z.fromSlice(&[_]u32{ 1, 2 }), .{});
}

test "nesting is associative, and a tuple may stand where a pipe may" {
    const items = [_]u32{ 1, 2, 3, 4 };
    const flat = z.pipe(.{ z.filter(even), z.map(double), z.fold(@as(u32, 0), add), z.forEach(store) });
    const left = z.pipe(.{ z.pipe(.{ z.filter(even), z.map(double) }), z.fold(@as(u32, 0), add), z.forEach(store) });
    const right = z.pipe(.{ z.filter(even), .{ z.map(double), .{ z.fold(@as(u32, 0), add), z.forEach(store) } } });
    inline for (.{ flat, left, right }) |p| {
        var log: Log = .{};
        try p.run(z.fromSlice(&items), .{&log});
        try log.expect(&.{12});
    }
}

test "tap passes the item on, scan emits every state" {
    var log: Log = .{};
    var seen: Count = .{};
    const p = z.pipe(.{ z.tap(count), z.scan(@as(u32, 10), add), z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{ &log, &seen });
    try log.expect(&.{ 11, 13, 16 });
    try std.testing.expectEqual(3, seen.get());
}

test "fold emits once at the end, also of no items, and its seed is a value" {
    inline for ([_]u32{ 0, 100 }) |seed| {
        var log: Log = .{};
        const p = z.pipe(.{ z.fold(seed, add), z.forEach(store) });
        try p.run(z.fromSlice(&[_]u32{ 1, 2 }), .{&log});
        try p.run(z.fromSlice(&[_]u32{}), .{&log});
        try log.expect(&.{ seed + 3, seed });
    }
}

test "take and skip count, and their counts are values" {
    inline for ([_]usize{ 0, 1, 2, 9 }) |n| {
        var taken: Log = .{};
        var skipped: Log = .{};
        const items = [_]u32{ 1, 2, 3 };
        try z.pipe(.{ z.take(n), z.forEach(store) }).run(z.fromSlice(&items), .{&taken});
        try z.pipe(.{ z.skip(n), z.forEach(store) }).run(z.fromSlice(&items), .{&skipped});
        try taken.expect(items[0..@min(n, items.len)]);
        try skipped.expect(items[@min(n, items.len)..]);
    }
}

test "flatten emits every element and stops in the middle of one item" {
    var log: Log = .{};
    const rows = [_][]const u32{ &.{ 1, 2 }, &.{}, &.{ 3, 4, 5 }, &.{6} };
    try z.pipe(.{ z.flatten(), z.take(4), z.forEach(store) }).run(z.fromSlice(&rows), .{&log});
    try log.expect(&.{ 1, 2, 3, 4 });
}

test "a pipe that is done stops its source, and stays done" {
    var log: Log = .{};
    var seen: Count = .{};
    const p = z.pipe(.{ z.tap(count), z.takeWhile(below), z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 7, 1, 1 }), .{ &log, &seen, Limit{ .value = 5 } });
    try log.expect(&.{ 1, 2 });
    try std.testing.expectEqual(3, seen.get());

    // Pushed to again, by a fold that owes its result, it refuses.
    var late: Log = .{};
    const refusing = z.pipe(.{ z.fold(@as(u32, 0), add), z.takeWhile(below), z.forEach(store) });
    try refusing.run(z.fromSlice(&[_]u32{ 4, 4 }), .{ &late, Limit{ .value = 5 } });
    try late.expect(&.{});
}

test "a fold after take still emits what it has" {
    var log: Log = .{};
    const p = z.pipe(.{ z.take(2), z.fold(@as(u32, 0), add), z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4 }), .{&log});
    try log.expect(&.{3});
}

test "dependencies are bound by type, to every handler that asks" {
    var log: Log = .{};
    const p = z.pipe(.{ z.filter(below), z.takeWhile(below), z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 9, 2 }), .{ Limit{ .value = 5 }, &log });
    try log.expect(&.{ 1, 2 });
}

test "every run starts fresh, also for a pipe that appears twice" {
    var log: Log = .{};
    const one = z.take(1);
    const p = z.pipe(.{ z.branch(.{ one, one }), z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2 }), .{&log});
    try p.run(z.fromSlice(&[_]u32{ 7, 8 }), .{&log});
    try log.expect(&.{ 1, 1, 7, 7 });
}

test "recover a mapping failure and continue" {
    const H = struct {
        fn recover(item: error{Three}!u32) u32 {
            return item catch 30;
        }
    };
    var log: Log = .{};
    const p = z.pipe(.{ z.map(failOnThree), z.map(H.recover), z.fold(0, add), z.forEach(store) });
    p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4 }), .{&log}) catch |err| switch (err) {};
    try log.expect(&.{37});
}

test "fallible effects produce error!void items which a typed sink must consume" {
    const H = struct {
        fn write(item: u32) error{Failed}!void {
            if (item == 2) return error.Failed;
        }
        fn record(log: *Log, result: error{Failed}!void) void {
            result catch return store(log, 9);
            store(log, 1);
        }
    };
    var log: Log = .{};
    try z.pipe(.{ z.map(H.write), z.forEach(H.record) }).run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{&log});
    try log.expect(&.{ 1, 9, 1 });
}

// --- branch -------------------------------------------------------------------

test "branch gives each item to every path, and the paths emit in order" {
    var log: Log = .{};
    const p = z.pipe(.{ z.branch(.{ z.map(double), z.filter(even) }), z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{&log});
    try log.expect(&.{ 2, 4, 2, 6 });
}

test "a path that ends in a sink consumes its items" {
    var log: Log = .{};
    var seen: Count = .{};
    const p = z.pipe(.{ z.branch(.{ z.forEach(count), z.map(double) }), z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2 }), .{ &log, &seen });
    try log.expect(&.{ 2, 4 });
    try std.testing.expectEqual(2, seen.get());

    // Of sinks alone, a branch is a sink.
    var other: Count = .{};
    try z.branch(.{ z.forEach(count), .{ z.filter(even), z.forEach(count) } }).run(z.fromSlice(&[_]u32{ 1, 2 }), .{&other});
    try std.testing.expectEqual(3, other.get());
}

test "what follows a branch is finished once, after every path" {
    var log: Log = .{};
    const first = z.pipe(.{ z.take(2), z.fold(@as(u32, 0), add) });
    const rest = z.pipe(.{ z.skip(2), z.fold(@as(u32, 0), add) });
    const total = z.pipe(.{ z.branch(.{ first, rest }), z.fold(@as(u32, 100), add), z.forEach(store) });
    try total.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4 }), .{&log});
    try log.expect(&.{110});
}

test "a path that stops early emits its own result immediately" {
    var log: Log = .{};
    const first = z.pipe(.{ z.take(2), z.fold(@as(u32, 0), add) });
    const p = z.pipe(.{ z.branch(.{ first, z.map(double) }), z.take(3), z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4, 5, 6 }), .{&log});
    try log.expect(&.{ 2, 3, 4 });
}

test "a branch is done when every path is, and then stops its source" {
    var log: Log = .{};
    var seen: Count = .{};
    const p = z.pipe(.{ z.tap(count), z.branch(.{ z.take(1), z.take(2) }), z.fold(@as(u32, 0), add), z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4, 5 }), .{ &log, &seen });
    try log.expect(&.{4});
    try std.testing.expectEqual(2, seen.get());
}

test "a branch is done when what follows it is" {
    var log: Log = .{};
    var seen: Count = .{};
    const p = z.pipe(.{ z.tap(count), z.branch(.{ z.map(double), z.filter(even) }), z.take(3), z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4, 5 }), .{ &log, &seen });
    try log.expect(&.{ 2, 4, 2 });
    try std.testing.expectEqual(2, seen.get());
}

test "branches nest, and one path is as good as none" {
    var log: Log = .{};
    const inner = z.branch(.{ z.map(double), z.branch(.{z.filter(even)}) });
    const p = z.pipe(.{ z.branch(.{ inner, z.take(1) }), z.fold(@as(u32, 0), add), z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{&log});
    try log.expect(&.{12 + 2 + 1});
}

// --- route --------------------------------------------------------------------

test "route gives an item to the first case that matches" {
    var log: Log = .{};
    const p = z.pipe(.{
        z.route(.{
            z.when(even, .{z.map(double)}),
            z.when(below, z.map(add10)),
            z.otherwise(.{z.map(add100)}),
        }),
        z.forEach(store),
    });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 7, 4 }), .{ &log, Limit{ .value = 5 } });
    try log.expect(&.{ 11, 4, 107, 8 });
}
fn add10(item: u32) u32 {
    return item + 10;
}
fn add100(item: u32) u32 {
    return item + 100;
}

test "an item no case matches is dropped" {
    var log: Log = .{};
    try z.pipe(.{ z.route(.{z.when(even, .{z.map(double)})}), z.forEach(store) }).run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{&log});
    try log.expect(&.{4});
}

test "a case that is done still owns what it matches" {
    var log: Log = .{};
    const p = z.pipe(.{
        z.route(.{
            z.when(even, .{z.take(1)}),
            z.otherwise(.{z.map(add100)}),
        }),
        z.forEach(store),
    });
    try p.run(z.fromSlice(&[_]u32{ 2, 4, 1, 6 }), .{&log});
    try log.expect(&.{ 2, 101 });
}

test "a routed take remembers a stop from a later operator" {
    var seen: Count = .{};
    var log: Log = .{};
    const p = z.pipe(.{
        z.route(.{
            z.when(even, .{ z.take(8), z.tap(count), z.take(1) }),
            z.otherwise(z.take(2)),
        }),
        z.forEach(store),
    });
    try p.run(z.fromSlice(&[_]u32{ 2, 4, 1, 6, 3 }), .{ &seen, &log });
    try log.expect(&.{ 2, 1, 3 });
    try std.testing.expectEqual(1, seen.get());
}

test "a handled error item cannot reopen a routed take" {
    const H = struct {
        fn record(log: *Log, result: error{Three}!u32) void {
            store(log, result catch return);
        }
    };
    var log: Log = .{};
    const p = z.pipe(.{ z.route(.{ z.when(even, z.take(1)), z.otherwise(z.take(1)) }), z.map(failOnThree), z.forEach(H.record) });
    try p.run(z.fromSlice(&[_]u32{ 3, 5, 2 }), .{&log});
    try log.expect(&.{2});
}

test "a route is done when what follows it is" {
    var log: Log = .{};
    var seen: Count = .{};
    const p = z.pipe(.{
        z.tap(count),
        z.route(.{
            z.when(even, .{z.map(double)}),
            z.otherwise(.{z.map(add100)}),
        }),
        z.take(1),
        z.forEach(store),
    });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{ &log, &seen });
    try log.expect(&.{101});
    try std.testing.expectEqual(1, seen.get());
}

test "a route is done when the last value of a case was all that was wanted" {
    // The case is done with its first item and emits its sum at once,
    // which is the one item `take` wanted: the source is not asked again.
    var log: Log = .{};
    var seen: Count = .{};
    const p = z.pipe(.{
        z.tap(count),
        z.route(.{
            z.when(even, .{ z.take(1), z.fold(@as(u32, 0), add) }),
            z.otherwise(.{z.map(add100)}),
        }),
        z.take(1),
        z.forEach(store),
    });
    try p.run(z.fromSlice(&[_]u32{ 2, 4, 1 }), .{ &log, &seen });
    try log.expect(&.{2});
    try std.testing.expectEqual(1, seen.get());
}

test "cases fold apart and meet in one fold" {
    var log: Log = .{};
    const p = z.pipe(.{
        z.route(.{
            z.when(even, .{z.fold(@as(u32, 0), add)}),
            z.otherwise(.{z.fold(@as(u32, 1000), add)}),
        }),
        z.scan(@as(u32, 0), add),
        z.forEach(store),
    });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4 }), .{&log});
    try log.expect(&.{ 6, 1010 });
}

test "one generic pipe infers different source types on each run" {
    const Handlers = struct {
        fn identity(item: anytype) @TypeOf(item) {
            return item;
        }
        fn widen(item: anytype) u32 {
            return item;
        }
    };
    const p = z.pipe(.{
        z.pipe(.{ z.flatten(), z.map(Handlers.identity) }),
        z.map(Handlers.widen),
        z.fold(0, add),
        z.forEach(store),
    });
    var log: Log = .{};
    try p.run(z.fromSlice(&[_][2]u8{ .{ 1, 2 }, .{ 3, 4 } }), .{&log});
    try p.run(z.fromSlice(&[_][1]u16{ .{1000}, .{2000} }), .{&log});
    try log.expect(&.{ 10, 3000 });
}

test "an error is an item, distinct from null and from skipping" {
    const H = struct {
        const Result = error{Three}!?u32;
        fn maybe(item: u32) Result {
            return if (item == 0) null else try failOnThree(item);
        }
        fn record(log: *Log, item: Result) void {
            store(log, (item catch 30) orelse 10);
        }
    };
    var log: Log = .{};
    const p = z.pipe(.{ z.skip(1), z.take(4), z.map(H.maybe), z.forEach(H.record) });
    p.run(z.fromSlice(&[_]u32{ 9, 0, 2, 3, 4, 5 }), .{&log}) catch |err| switch (err) {};
    try log.expect(&.{ 10, 2, 30, 4 });
}

test "an error union can be the accumulator and a later item can recover it" {
    const H = struct {
        const State = error{Three}!u32;
        fn reduce(acc: State, item: u32) State {
            return (acc catch 0) + try failOnThree(item);
        }
        fn record(log: *Log, item: State) void {
            store(log, item catch 30);
        }
    };
    var log: Log = .{};
    const p = z.branch(.{
        .{ z.scan(0, H.reduce), z.forEach(H.record) },
        .{ z.fold(0, H.reduce), z.forEach(H.record) },
    });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4 }), .{&log});
    try log.expect(&.{ 1, 3, 30, 4, 4 });
}

test "rejoining routes carry the same error union" {
    const H = struct {
        fn failed(item: error{Three}!u32) bool {
            if (item) |_| return false else |_| return true;
        }
        fn recover(item: error{Three}!u32) u32 {
            return item catch 30;
        }
        fn success(item: error{Three}!u32) u32 {
            return item catch unreachable;
        }
    };
    const p = z.pipe(.{
        z.map(failOnThree),
        z.route(.{
            z.when(H.failed, z.map(H.recover)),
            z.otherwise(z.map(H.success)),
        }),
        z.forEach(store),
    });
    var log: Log = .{};
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4 }), .{&log});
    try log.expect(&.{ 1, 2, 30, 4 });
}

test "a named handler can accept an inferred error set" {
    const H = struct {
        fn parse(x: u32) !u32 {
            if (x == 2) return error.Bad;
            return x;
        }
        fn resolve(x: error{Bad}!u32) u32 {
            return x catch 20;
        }
        fn sum(total: u32, x: error{Bad}!u32) u32 {
            return total + resolve(x);
        }
    };
    const src = z.fromSlice(&[_]u32{ 1, 2, 3 });
    var log = Log{};
    try z.pipe(.{ z.map(H.parse), z.map(H.resolve), z.forEach(store) }).run(src, .{&log});
    try z.pipe(.{ z.map(H.parse), z.fold(0, H.sum), z.forEach(store) }).run(src, .{&log});
    try log.expect(&.{ 1, 20, 3, 24 });
}

test "leading skip releases the original slice even after early stop" {
    const Fixture = struct {
        const items = [_]u32{ 10, 20, 30, 40 };
        const Source = @TypeOf(z.fromSlice(&items));
        fn open() Source {
            return z.fromSlice(&items);
        }
        fn close(log: *Log, src: *Source) void {
            for (src.items) |v| store(log, v);
        }
    };
    const src = z.resource(Fixture.Source, Fixture.open, Fixture.close);
    const head = z.pipe(.{ z.skip(2), z.take(1) });
    var log: Log = .{};
    try z.pipe(.{ head, z.forEach(store) }).run(src, .{&log});
    try log.expect(&.{ 30, 10, 20, 30, 40 });
}

test "skip counts only the values that reach it" {
    var log: Log = .{};
    const items = [_]u32{ 1, 2, 3, 4 };
    const p = z.pipe(.{ z.tap(store), z.filter(even), z.skip(1), z.forEach(store) });
    try p.run(z.fromSlice(&items), .{&log});
    try log.expect(&.{ 1, 2, 3, 4, 4 });
}

test "a leading skip accepts the largest count and flushes an empty fold" {
    var log: Log = .{};
    const p = z.pipe(.{ z.skip(std.math.maxInt(usize)), z.fold(@as(u32, 7), add), z.forEach(store) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{&log});
    try log.expect(&.{7});
}

test "flatten accepts array values and pointers and respects a stop within a row" {
    const H = struct {
        fn row(x: u32) [3]u32 {
            return .{ x, x + 1, x + 2 };
        }
    };
    const rows = [_][3]u32{ H.row(1), H.row(4) };
    const refs = [_]*const [3]u32{ &rows[0], &rows[1] };
    const total = z.pipe(.{ z.flatten(), z.take(4), z.fold(0, add), z.forEach(store) });
    var log: Log = .{};
    try z.pipe(.{ z.map(H.row), total }).run(z.fromSlice(&[_]u32{ 1, 4 }), .{&log});
    try total.run(z.fromSlice(&refs), .{&log});
    try total.run(z.fromSlice(&[_][0]u32{.{}}), .{&log});
    try log.expect(&.{ 10, 10, 0 });
}
