const std = @import("std");
const internal = @import("zrx_test");
const z = internal.zrx;
const equal = std.testing.expectEqual;

fn expectBytes(comptime op: z.Operator, source: anytype, expected: []const u8) !void {
    const H = struct {
        var buffer: [32]u8 = undefined;
        var out: std.Io.Writer = undefined;

        fn save(item: u8) void {
            out.writeByte(item) catch unreachable;
        }
    };
    H.out = .fixed(&H.buffer);
    try z.run(z.pipe(.{ op, z.forEach(H.save) }), source);
    try std.testing.expectEqualSlices(u8, expected, H.out.buffered());
}

fn add(total: u8, item: u8) u8 {
    return total + item;
}

fn even(item: u8) bool {
    return item % 2 == 0;
}

test "skip counts only delivered items and resets on every run" {
    const items = "abcdef";
    const source = z.fromSlice(items);
    inline for (.{ 0, 1, 5, 6, 7, std.math.maxInt(usize) }) |n| {
        try expectBytes(z.skip(n), source, items[@min(n, items.len)..]);
    }
    const once = z.ops.skip(1);
    const p = z.pipe(.{ z.filter(even), once, once });
    try expectBytes(p, source, "f");
    try expectBytes(p, source, "f");
    try expectBytes(z.pipe(.{ z.skip(10), z.fold(7, add) }), source, &.{7});
}

test "skip, takeWhile and scan match every short prefix and stop position" {
    const H = struct {
        var seen: usize = 0;
        fn count(_: u8) void {
            seen += 1;
        }
        fn nonzero(item: u8) bool {
            return item != 0;
        }
    };
    const totals = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
    inline for (0..totals.len + 2) |n| {
        const p = z.pipe(.{ z.tap(H.count), z.skip(n), z.takeWhile(H.nonzero), z.scan(0, add) });
        for (0..totals.len + 1) |len| {
            for (0..len + 1) |stop| {
                var items: [totals.len]u8 = @splat(1);
                if (stop < len) items[stop] = 0;
                const start = @min(len, n);
                const kept = std.mem.sliceTo(items[start..len], 0);
                H.seen = 0;
                try expectBytes(p, z.fromSlice(items[0..len]), totals[0..kept.len]);
                try equal(@min(len, start + kept.len + 1), H.seen);
            }
        }
    }
}

test "takeWhile consumes exactly the first rejected item and leaves the iterator resumable" {
    const H = struct {
        var calls: usize = 0;
        fn keep(word: []const u8) bool {
            calls += 1;
            return word.len == 1;
        }
        fn first(word: []const u8) u8 {
            return word[0];
        }
    };
    var words = std.mem.tokenizeScalar(u8, "a b stop c", ' ');
    const p = z.pipe(.{ z.ops.takeWhile(H.keep), z.map(H.first) });
    try expectBytes(p, z.fromIterator(&words), "ab");
    try equal(3, H.calls);
    try std.testing.expectEqualStrings("c", words.next().?);
}

test "takeWhile rejects the first item or accepts everything and still flushes a fold once" {
    const p = z.pipe(.{ z.takeWhile(even), z.fold(7, add) });
    try expectBytes(p, z.fromSlice(&[_]u8{}), &.{7});
    try expectBytes(p, z.fromSlice(&[_]u8{ 1, 2 }), &.{7});
    try expectBytes(p, z.fromSlice(&[_]u8{ 2, 4 }), &.{13});
}

test "tap observes the original item before downstream and stops with it" {
    const H = struct {
        var log: [4]u8 = undefined;
        var n: usize = 0;
        fn note(item: anytype) void {
            log[n] = item;
            n += 1;
        }
    };
    const p = z.pipe(.{ z.ops.tap(H.note), z.map(std.ascii.toUpper), z.take(2), z.forEach(H.note) });
    try z.run(p, z.fromSlice("abc"));
    try equal(4, H.n);
    try std.testing.expectEqualStrings("aAbB", &H.log);
}

test "scan emits only updated states, with independent state per occurrence and run" {
    const running = z.ops.scan(1, add);
    try expectBytes(running, z.fromSlice(&[_]u8{}), &.{});
    const items = z.fromSlice(&[_]u8{ 1, 2, 3 });
    try expectBytes(running, items, &.{ 2, 4, 7 });
    const twice = z.pipe(.{ running, running });
    try expectBytes(twice, items, &.{ 3, 7, 14 });
    try expectBytes(twice, items, &.{ 3, 7, 14 });
}

test "scan infers a generic reducer state from its typed seed across concat" {
    const H = struct {
        fn sum(total: anytype, x: u8) @TypeOf(total) {
            return total + x;
        }
        var result: u64 = 0;
        fn save(x: u64) void {
            result += x;
        }
    };
    const p = z.pipe(.{ z.skip(1), z.scan(@as(u64, 1000), H.sum), z.forEach(H.save) });
    try z.run(p, z.concat(.{ z.range(u8, 0, 3), z.fromValue(@as(u8, 3)) }));
    try equal(1001 + 1003 + 1006, H.result);
}

test "fold and scan preserve a bound callback used as the seed" {
    const Callback = z.Bound(add, 1);
    const H = struct {
        pub fn get(_: @This(), T: type) T {
            return 42;
        }
        fn keep(state: Callback, _: u8) Callback {
            return state;
        }
        fn read(state: Callback) u8 {
            return state.call(.{@as(u8, 0)});
        }
    };
    const seed: Callback = comptime .init(H{});
    const deps = .{z.value(@as(u8, 7))};
    const final = z.provide(.{ z.fold(seed, H.keep), z.map(H.read) }, deps);
    const running = z.provide(.{ z.scan(seed, H.keep), z.map(H.read) }, deps);
    try expectBytes(final, z.fromSlice(&[_]u8{}), &.{42});
    try expectBytes(running, z.fromSlice("ab"), &.{ 42, 42 });
}

test "scan emits its exact error union state and can recover on the next item" {
    const State = error{Reset}!u8;
    const H = struct {
        fn update(state: State, item: u8) State {
            if (item == 0) return error.Reset;
            return (state catch 0) + item;
        }
        fn read(state: State) u8 {
            return state catch 255;
        }
    };
    const p = z.pipe(.{ z.scan(error.Reset, H.update), z.map(H.read) });
    try expectBytes(p, z.fromSlice(&[_]u8{ 2, 3, 0, 2 }), &.{ 2, 5, 255, 2 });
}

test "tap, takeWhile and scan share borrowed dependencies and stop before another push" {
    const Counter = struct {
        n: u8 = 0,

        fn count(self: *@This(), _: u8) void {
            self.n += 1;
        }
        fn keep(self: *const @This(), _: u8) bool {
            return self.n < 3;
        }
        fn update(self: *const @This(), total: u8, item: u8) u8 {
            return total + item + self.n;
        }
    };
    const p = z.provide(.{
        z.tap(Counter.count), z.takeWhile(Counter.keep), z.scan(0, Counter.update),
    }, .{z.value(Counter{})});
    try expectBytes(p, z.range(u8, 1, 6), &.{ 2, 6 });
    try expectBytes(p, z.range(u8, 1, 6), &.{ 2, 6 });
}

test "a local stop resets skip and scan for the next row, a downstream stop ends the stream" {
    const H = struct {
        var rows: usize = 0;
        fn count(_: []const u8) void {
            rows += 1;
        }
        fn keep(item: u8) bool {
            return item != 0;
        }
    };
    const rows = [_][]const u8{ &.{ 9, 2, 0, 4 }, &.{ 8, 1, 3, 2 }, &.{ 7, 6 } };
    const row = z.using(.{}, .{ z.flatten(), z.skip(1), z.takeWhile(H.keep), z.scan(0, add) });
    const p = z.pipe(.{ z.tap(H.count), row, z.take(3) });
    try expectBytes(p, z.fromSlice(&rows), &.{ 2, 1, 4 });
    try equal(2, H.rows);
}

test "typed tap and takeWhile preserve error items for a typed scan" {
    const Item = error{Bad}!u8;
    const H = struct {
        var errors: usize = 0;
        fn observe(item: Item) void {
            _ = item catch {
                errors += 1;
            };
        }
        fn keep(item: Item) bool {
            return (item catch return true) != 0;
        }
        fn update(total: u8, item: Item) u8 {
            return total + (item catch 10);
        }
    };
    const items = [_]Item{ 1, error.Bad, 2, 0, error.Bad };
    const p = z.pipe(.{ z.tap(H.observe), z.takeWhile(H.keep), z.scan(0, H.update) });
    try expectBytes(p, z.fromSlice(&items), &.{ 1, 11, 13 });
    try equal(1, H.errors);
}

test "manual early stop reaches the caller and scan has no pending result" {
    const H = struct {
        var sum: u8 = 0;
        fn save(x: u8) void {
            sum += x;
        }
    };
    const p = z.pipe(.{ z.skip(1), z.takeWhile(even), z.scan(1, add), z.forEach(H.save) });
    var stream: p.Stream(u8) = .empty;
    var input = try stream.init();
    try equal(.more, input.push(9));
    try equal(.more, input.push(2));
    try equal(.done, input.push(3));
    input.deinit();
    try equal(3, H.sum);
}

test "stateless handlers add no storage and scan stores only the accumulator" {
    const H = struct {
        fn ignore(_: u8) void {}
    };
    const p = z.pipe(.{ z.tap(H.ignore), z.takeWhile(even) });
    try equal(0, @sizeOf(internal.Instance(p, u8, void, void)));
    try equal(@sizeOf(u8), @sizeOf(internal.Instance(z.scan(0, add), u8, void, void)));
}

test "skipWhile tests only the prefix and the first non-match" {
    const H = struct {
        var calls: usize = 0;
        fn space(x: u8) bool {
            calls += 1;
            return x == ' ';
        }
    };
    const op = z.ops.skipWhile(H.space);
    for ([_][]const u8{ "", "   ", "a b", "  a b  " }) |items| {
        H.calls = 0;
        const expected = std.mem.trimStart(u8, items, " ");
        try expectBytes(op, z.fromSlice(items), expected);
        try equal(@min(items.len, items.len - expected.len + 1), H.calls);
    }
}

test "skipWhile spans concatenated sources and resets for each inner pipe" {
    const op = z.skipWhile(std.ascii.isWhitespace);
    const rows = [_][]const u8{ "  a", " b ", "  ", "\tc" };
    const joined = z.concat(.{ z.fromSlice(rows[0]), z.fromSlice(rows[1]) });
    try expectBytes(op, joined, "a b ");
    try expectBytes(z.using(.{}, .{ z.flatten(), op }), z.fromSlice(&rows), "ab c");
}

test "skipWhile and filterMap borrow dependencies and stop at the last requested result" {
    const State = struct {
        seen: u8 = 0,
        fn header(self: *const @This(), word: []const u8) bool {
            if (self.seen != 0) unreachable;
            return word[0] == '#';
        }
        fn singlePosition(self: *@This(), word: []const u8) ?u8 {
            self.seen += 1;
            return if (word.len == 1) self.seen else null;
        }
    };
    var words = std.mem.tokenizeScalar(u8, "#header abc x # y", ' ');
    const p = z.provide(.{
        z.skipWhile(State.header), z.ops.filterMap(State.singlePosition), z.take(2),
    }, .{z.value(State{})});
    try expectBytes(p, z.fromIterator(&words), &.{ 2, 3 });
    try std.testing.expectEqualStrings("y", words.next().?);
}

test "filterMap unwraps one optional layer and keeps a present null" {
    const H = struct {
        fn identity(x: anytype) @TypeOf(x) {
            return x;
        }
        fn read(x: ?u8) u8 {
            return x orelse 99;
        }
    };
    const values = [_]??u8{ null, @as(?u8, null), 0, 7, null };
    const op = z.filterMap(H.identity);
    try expectBytes(z.pipe(.{ op, z.map(H.read) }), z.fromSlice(&values), &.{ 99, 0, 7 });
    try expectBytes(op, z.fromSlice(&[_]?u8{ null, null }), &.{});
    try expectBytes(op, z.fromSlice(&[_]?u8{}), &.{});
}

test "filterMap emits exact errors and skips nulls without ending the stream" {
    const H = struct {
        fn parse(x: u8) error{Invalid}!?u8 {
            if (x == ' ') return null;
            if (!std.ascii.isDigit(x)) return error.Invalid;
            return x - '0';
        }
        fn below(x: error{Invalid}!u8) bool {
            return (x catch return false) < 2;
        }
        fn recover(x: error{Invalid}!u8) ?u8 {
            return x catch 99;
        }
    };
    const p = z.pipe(.{ z.filterMap(H.parse), z.skipWhile(H.below), z.filterMap(H.recover) });
    try expectBytes(p, z.fromSlice("0 1x 2 0y"), &.{ 99, 2, 0, 99 });
}

test "drain runs upstream effects including flush and adds no storage" {
    const H = struct {
        var seen: usize = 0;
        var total: u8 = 0;
        fn count(_: u8) void {
            seen += 1;
        }
        fn save(x: u8) void {
            total = x;
        }
    };
    const p = z.pipe(.{ z.tap(H.count), z.fold(1, add), z.tap(H.save), z.ops.drain() });
    try z.run(p, z.range(u8, 1, 4));
    try equal(3, H.seen);
    try equal(7, H.total);
    try z.run(p, z.fromSlice(&[_]u8{}));
    try equal(1, H.total);
    try equal(0, @sizeOf(internal.Instance(z.drain(), u8, void, void)));
}
