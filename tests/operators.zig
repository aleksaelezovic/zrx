const std = @import("std");
const z = @import("zrx_test").zrx;
const equal = std.testing.expectEqual;

fn expectBytes(comptime op: type, source: anytype, expected: []const u8) !void {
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
    const final = z.provide(deps, .{ z.fold(seed, H.keep), z.map(H.read) });
    const running = z.provide(deps, .{ z.scan(seed, H.keep), z.map(H.read) });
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
    const p = z.provide(.{z.value(Counter{})}, .{
        z.tap(Counter.count), z.takeWhile(Counter.keep), z.scan(0, Counter.update),
    });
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
    var stream = p.init(.empty);
    var input = try stream.open();
    try equal(.more, input.push(@as(u8, 9)));
    try equal(.more, input.push(@as(u8, 2)));
    try equal(.done, input.push(@as(u8, 3)));
    input.close();
    try equal(3, H.sum);
}

test "stateless handlers add no storage and scan stores only the accumulator" {
    const H = struct {
        fn ignore(_: u8) void {}
    };
    const p = z.pipe(.{ z.tap(H.ignore), z.takeWhile(even) });
    try equal(0, stateSize(p));
    try equal(@sizeOf(u8), stateSize(z.scan(0, add)));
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
    const p = z.provide(.{z.value(State{})}, .{
        z.skipWhile(State.header), z.ops.filterMap(State.singlePosition), z.take(2),
    });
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
    try equal(0, stateSize(z.drain()));
}

test "batch emits full groups immediately and retains independent values after close" {
    try equal(0, stateSize(z.batch(u32, 1)));
    const bytes = "abcdefghijklmnopq";
    inline for (.{ 1, 2, 3, 4, 5, 8, 9, 17 }) |n| {
        const Sink = struct {
            groups: [bytes.len]z.Batch(u8, n) = undefined,
            count: usize = 0,

            fn save(self: *@This(), group: z.ops.Batch(u8, n)) void {
                self.groups[self.count] = group;
                self.count += 1;
            }
        };
        const P = z.pipe(.{ z.ops.batch(u8, n), z.forEach(Sink.save) });
        for (0..bytes.len + 1) |len| {
            var out: Sink = .{};
            var deps = .{&out};
            var owner = P.init(z.Deps.empty.extend(&deps));
            var input = try owner.open();
            for (bytes[0..len], 1..) |byte, sent| {
                try equal(.more, input.push(byte));
                try equal(sent / n, out.count);
            }
            input.close();

            var expected = std.mem.window(u8, bytes[0..len], n, n);
            for (out.groups[0..out.count]) |*group| {
                try std.testing.expectEqualStrings(expected.next().?, group.slice());
            }
            try equal(null, expected.next());
        }
    }
}

test "batch spans concat, flushes after upstream stop and respects downstream stop" {
    const H = struct {
        var sent: usize = 0;
        fn count(_: u8) void {
            sent += 1;
        }
        fn last(group: z.Batch(u8, 3)) u8 {
            return group.slice()[group.len - 1];
        }
    };
    const source = z.concat(.{ z.fromSlice("ab"), z.fromSlice("cdefg") });
    const groups = z.pipe(.{ z.batch(u8, 3), z.map(H.last) });
    try expectBytes(groups, source, "cfg");
    try expectBytes(z.pipe(.{ z.take(5), groups }), source, "ce");
    try expectBytes(z.pipe(.{ z.tap(H.count), groups, z.take(1) }), source, "c");
    try equal(3, H.sent);
}

test "batch flushes per inner pipe and nested batches flush in stream order" {
    const H = struct {
        fn sizes(groups: z.Batch(z.Batch(u8, 2), 2)) u8 {
            var size: u8 = 0;
            for (groups.slice()) |group| size = size * 10 + @as(u8, @intCast(group.len));
            return size;
        }
    };
    const rows = [_][]const u8{ "abc", "", "d", "efgh" };
    const p = z.pipe(.{ z.using(.{}, .{ z.flatten(), z.batch(u8, 2) }), z.batch(z.Batch(u8, 2), 2), z.map(H.sizes) });
    try expectBytes(p, z.fromSlice(&rows), &.{ 21, 12, 2 });
    try expectBytes(z.pipe(.{ z.batch(u8, 2), z.batch(z.Batch(u8, 2), 2), z.map(H.sizes) }), z.fromSlice("abcde"), &.{ 22, 1 });
}

test "explicit batches retain optional and borrowed items" {
    const H = struct {
        fn optional(x: u8) ?u8 {
            return if (x == 0) null else x;
        }
        fn unpack(group: z.Batch(?u8, 2)) u8 {
            return group.slice()[0] orelse 99;
        }
        fn change(group: z.Batch(*u8, 2)) void {
            for (group.slice()) |ptr| ptr.* += 1;
        }
    };
    const op = z.batch(?u8, 2);
    try expectBytes(z.pipe(.{ z.map(H.optional), op, z.map(H.unpack) }), z.range(u8, 0, 5), &.{ 99, 2, 4 });
    var items = [_]u8{ 1, 2, 3 };
    try z.run(z.pipe(.{ z.batch(*u8, 2), z.forEach(H.change) }), z.fromSlice(&[_]*u8{ &items[0], &items[1], &items[2] }));
    try std.testing.expectEqualSlices(u8, &.{ 2, 3, 4 }, &items);
}

test "batch counts past 255 on both full and partial emissions" {
    const H = struct {
        var groups: [2]z.Batch(u16, 257) = undefined;
        var count: usize = 0;
        fn save(group: z.Batch(u16, 257)) void {
            groups[count] = group;
            count += 1;
        }
    };
    try z.run(z.pipe(.{ z.batch(u16, 257), z.forEach(H.save) }), z.range(u16, 0, 513));
    try equal(2, H.count);
    try equal(257, H.groups[0].len);
    try equal(256, H.groups[1].len);
    for (&H.groups, 0..) |*group, index| {
        for (group.slice(), 0..) |item, i| try equal(index * 257 + i, item);
    }
}

test "batch and flatten round trip full groups and a partial flush" {
    const bytes = "abcdefghijk";
    inline for (.{ 1, 2, 4, 5, 8, 16 }) |n| {
        const p = z.pipe(.{ z.batch(u8, n), z.flatten() });
        for (0..bytes.len + 1) |len| {
            try expectBytes(p, z.fromSlice(bytes[0..len]), bytes[0..len]);
        }
    }
    const nested = z.pipe(.{ z.batch(u8, 3), z.batch(z.Batch(u8, 3), 2), z.flatten(), z.flatten() });
    try expectBytes(nested, z.fromSlice(bytes), bytes);
    try equal(0, stateSize(z.flatten()));
}

test "flatten stops inside a full batch or a partial batch flushed by using" {
    const H = struct {
        var sent: usize = 0;
        fn count(_: u8) void {
            sent += 1;
        }
    };
    const p = z.pipe(.{ z.tap(H.count), z.batch(u8, 3), z.flatten(), z.take(4) });
    try expectBytes(p, z.fromSlice("abcdefg"), "abcd");
    try equal(6, H.sent);

    H.sent = 0;
    const rows = [_][]const u8{ "ab", "", "cde", "unread" };
    const inner = z.using(.{}, .{ z.flatten(), z.tap(H.count), z.batch(u8, 4) });
    try expectBytes(z.pipe(.{ inner, z.flatten(), z.take(4) }), z.fromSlice(&rows), "abcd");
    try equal(5, H.sent);
}

test "flatMap accepts batches by value and preserves exact error items" {
    const H = struct {
        const Item = error{Invalid}!u8;

        fn expand(x: u8) z.Batch(Item, 2) {
            return .{ .items = .{ x, error.Invalid }, .len = x % 3 };
        }

        fn recover(x: Item) u8 {
            return x catch '!';
        }
    };
    const p = z.flatMap(H.expand);
    try expectBytes(z.pipe(.{ p, z.map(H.recover) }), z.fromSlice("abcd"), "ab!d");
}

test "copying a reusable view before batching preserves each value through flush" {
    const H = struct {
        var scratch: [1]u8 = undefined;
        fn view(x: u8) []const u8 {
            scratch[0] = x;
            return &scratch;
        }
        fn copy(bytes: []const u8) [1]u8 {
            return bytes[0..1].*;
        }
    };
    const p = z.pipe(.{ z.map(H.view), z.map(H.copy), z.batch([1]u8, 2), z.flatten(), z.flatten() });
    try expectBytes(p, z.fromSlice("abc"), "abc");
}

test "flatMap borrows slices, skips empty rows and stops in the middle of a row" {
    const Rows = struct {
        data: []const []const u8,
        var calls: usize = 0;
        fn lookup(self: *const @This(), i: u8) []const u8 {
            calls += 1;
            return self.data[i];
        }
    };
    const rows = Rows{ .data = &.{ "", "ab", "cdef", "overread" } };
    const op = z.provide(.{z.value(rows)}, .{ z.ops.flatMap(Rows.lookup), z.take(4) });
    try expectBytes(op, z.range(u8, 0, 4), "abcd");
    try equal(3, Rows.calls);
}

test "flatMap owns returned arrays until the last nested push" {
    const H = struct {
        fn pair(x: u8) [2]u8 {
            return .{ x, x + 1 };
        }
        fn checked(x: u8) [2]error{Invalid}!u8 {
            return .{ x, error.Invalid };
        }
        fn recover(x: error{Invalid}!u8) u8 {
            return x catch '!';
        }
    };
    try expectBytes(z.pipe(.{ z.flatMap(H.pair), z.take(3) }), z.fromSlice("ace"), "abc");
    try expectBytes(z.pipe(.{ z.flatMap(H.checked), z.map(H.recover) }), z.fromSlice("ab"), "a!b!");
    try equal(0, stateSize(z.flatten()));
    try expectBytes(z.flatten(), z.fromSlice(&[_]*const [2]u8{ "ab", "cd" }), "abcd");
}

test "repeated pushes observe downstream stop during push or flush" {
    const H = struct {
        var closed: bool = false;
        var seen: usize = 0;
        fn observe(_: u8) void {
            seen += 1;
        }

        stopped: bool = false,
        pub fn push(ctx: anytype, items: []const u8) z.Flow {
            const flow = emit(ctx, items);
            ctx.state.stopped = flow == .done;
            return flow;
        }
        fn emit(ctx: anytype, items: []const u8) z.Flow {
            const out = ctx.dest;
            for (items) |x| if (out.push(x) == .done) return .done;
            return .more;
        }
        pub fn flush(ctx: anytype) void {
            if (ctx.state.stopped) return;
            const out = ctx.dest;
            closed = true;
            for ("def") |x| if (out.push(x) == .done) return;
        }
    };
    const rows = [_][]const u8{ "", "abc" };
    const op = z.pipe(.{ z.Stream(H), z.tap(H.observe), z.take(2) });
    try expectBytes(op, z.fromSlice(&rows), "ab");
    try std.testing.expect(!H.closed);
    try equal(2, H.seen);
    try expectBytes(op, z.fromSlice(rows[0..1]), "de");
    try std.testing.expect(H.closed);
    try equal(4, H.seen);
}

test "push and flush share the same output type" {
    const H = struct {
        pub fn push(ctx: anytype, x: u8) z.Flow {
            const out = ctx.dest;
            if (out.push(x) == .done) return .done;
            return out.push(x);
        }
        pub fn flush(ctx: anytype) void {
            const out = ctx.dest;
            _ = out.push(@as(u8, '!'));
        }
    };
    try expectBytes(z.Stream(H), z.fromSlice("ab"), "aabb!");
}

test "a stream can push a slice element by element or a single value" {
    const Expand = struct {
        var calls: usize = 0;
        var flushes: usize = 0;

        stopped: bool = false,
        pub fn push(ctx: anytype, row: []const u8) z.Flow {
            const flow = emit(ctx, row);
            ctx.state.stopped = flow == .done;
            return flow;
        }
        fn emit(ctx: anytype, row: []const u8) z.Flow {
            const out = ctx.dest;
            calls += 1;
            if (row.len == 0) return .more;
            switch (row[0]) {
                '!' => return .done,
                '#' => {
                    _ = out.push(@as(u8, '#'));
                    return .done;
                },
                '+' => for (row[1..]) |x| {
                    if (out.push(x) == .done) return .done;
                },
                else => return out.push(row[0]),
            }
            return .more;
        }
        pub fn flush(ctx: anytype) void {
            if (ctx.state.stopped) return;
            const out = ctx.dest;
            flushes += 1;
            for ("xy") |x| if (out.push(x) == .done) return;
        }
    };
    const op = z.Stream(Expand);
    const rows = [_][]const u8{ "", "a", "+", "+bcd", "e", "#", "unused" };
    try expectBytes(op, z.fromSlice(&rows), "abcde#");
    try equal(0, Expand.flushes);
    try equal(6, Expand.calls);
    Expand.calls = 0;
    try expectBytes(z.pipe(.{ op, z.take(3) }), z.fromSlice(&rows), "abc");
    try equal(4, Expand.calls);
    try equal(0, Expand.flushes);
    try expectBytes(op, z.fromSlice(&[_][]const u8{ "!", "ignored" }), "");
    try equal(0, Expand.flushes);
    try expectBytes(op, z.fromSlice(rows[0..4]), "abcdxy");
    try expectBytes(z.pipe(.{ op, z.take(1) }), z.fromSlice(rows[0..0]), "x");
    try equal(2, Expand.flushes);
}

test "repeated pushes from handler storage preserve explicit error items" {
    const Item = error{Invalid}!u8;
    const Expand = struct {
        values: [3]Item = undefined,

        pub fn push(ctx: anytype, x: u8) z.Flow {
            const out = ctx.dest;
            ctx.state.values = .{ x, error.Invalid, x };
            for (ctx.state.values) |value| if (out.push(value) == .done) return .done;
            return .more;
        }

        fn recover(value: Item) u8 {
            return value catch '!';
        }
    };
    try expectBytes(z.pipe(.{ z.Stream(Expand), z.map(Expand.recover) }), z.fromSlice("ab"), "a!ab!b");
}

test "flattening slices and arrays requires no persistent buffer" {
    const H = struct {
        fn pair(x: u8) [2]u8 {
            return .{ x, x };
        }
    };
    try equal(0, stateSize(z.flatMap(H.pair)));
    try equal(0, stateSize(z.flatten()));
}

test "flatten supports empty arrays, sentinel slices and nested borrowed rows" {
    const empty = [_][0]u8{ .{}, .{} };
    try expectBytes(z.flatten(), z.fromSlice(&empty), "");
    const rows = [_][:0]const u8{ "a", "", "bc" };
    try expectBytes(z.flatten(), z.fromSlice(&rows), "abc");
    const pages = [_][]const [:0]const u8{ &rows, &rows };
    try expectBytes(z.pipe(.{ z.flatten(), z.flatten(), z.take(4) }), z.fromSlice(&pages), "abca");
}

test "a stop midway through a slice flushes only the downstream partial batch" {
    const H = struct {
        var closed = false;
        stopped: bool = false,

        pub fn push(ctx: anytype, _: u8) z.Flow {
            const out = ctx.dest;
            for ("abcdef") |x| if (out.push(x) == .done) {
                ctx.state.stopped = true;
                return .done;
            };
            return .more;
        }
        pub fn flush(ctx: anytype) void {
            const out = ctx.dest;
            if (ctx.state.stopped) return;
            closed = true;
            for ("extra") |x| if (out.push(x) == .done) return;
        }

        fn last(group: z.Batch(u8, 3)) u8 {
            return group.slice()[group.len - 1];
        }
    };
    const op = z.pipe(.{ z.Stream(H), z.take(4), z.batch(u8, 3), z.map(H.last) });
    try expectBytes(op, z.fromSlice("12"), "cd");
    try std.testing.expect(!H.closed);
}

test "a generator stops computing as soon as its receiver closes" {
    const Generate = struct {
        var next: usize = 0;

        pub fn push(ctx: anytype, size: anytype) z.Flow {
            const out = ctx.dest;
            for (0..size) |i| {
                next += 1;
                if (out.push(@as(u8, @intCast('a' + i))) == .done) return .done;
            }
            return .more;
        }
    };
    const op = z.pipe(.{ z.Stream(Generate), z.take(5) });
    try expectBytes(op, z.fromSlice(&[_]usize{ 0, 2, 1024, 7 }), "ababc");
    try equal(5, Generate.next);
}

test "filterMap distinguishes a skipped item, a null payload and an exact error" {
    const H = struct {
        const Errors = error{Invalid};
        fn parse(x: u8) Errors!??u8 {
            return switch (x) {
                '-' => null,
                '?' => @as(?u8, null),
                '!' => error.Invalid,
                else => x,
            };
        }
        fn recover(value: Errors!?u8) u8 {
            return (value catch return '!') orelse '?';
        }
    };
    const op = z.filterMap(H.parse);
    try expectBytes(z.pipe(.{ op, z.map(H.recover) }), z.fromSlice("a-?!b"), "a?!b");
}

test "a local array can be borrowed throughout a synchronous push" {
    const H = struct {
        pub noinline fn push(ctx: anytype, item: anytype) z.Flow {
            const out = ctx.dest;
            const pair = [2]@TypeOf(item){ item, item };
            return out.push(&pair);
        }
    };
    const op = z.pipe(.{ z.Stream(H), z.flatten(), z.take(3) });
    try expectBytes(op, z.fromSlice("abc"), "aab");
}

test "adjacent uses of the same push handler compile and stop independently" {
    const H = struct {
        fn increment(x: u8) u8 {
            return x + 1;
        }
        fn present(x: u8) ?u8 {
            return if (x != 0) x else null;
        }
        fn keep(x: u8) bool {
            return x != 'x';
        }
    };
    const next = z.map(H.increment);
    const some = z.filterMap(H.present);
    const keep = z.filter(H.keep);
    const two = z.take(2);
    const op = z.pipe(.{ some, some, keep, keep, next, next, two, two });
    try expectBytes(op, z.fromSlice("\x00axbc"), "cd");
}

test "the same inline handler can borrow two different receivers" {
    const inc = z.Stream(struct {
        pub inline fn push(ctx: anytype, x: anytype) z.Flow {
            const out = ctx.dest;
            return out.push(x + 1);
        }
    });
    try expectBytes(z.pipe(.{ inc, inc }), z.fromSlice("ab"), "cd");
}

fn stateSize(comptime app: type) usize {
    var owner = app.init(.empty);
    const Handle = @TypeOf(owner.open() catch unreachable);
    return @sizeOf(@FieldType(Handle, "input"));
}
