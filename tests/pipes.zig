const std = @import("std");
const z = @import("zrx");

fn square(x: u32) u32 {
    return x * x;
}

fn add(sum: u64, x: u32) u64 {
    return sum + x;
}

test "a nested pipeline widens the item and reuses fresh state" {
    const H = struct {
        var result: u64 = 0;
        var calls: usize = 0;
        fn widen(x: u32) u64 {
            calls += 1;
            return x;
        }
        fn keep(x: u64) bool {
            return x % 2 == 0;
        }
        fn sum(a: u64, b: u64) u64 {
            return a + b;
        }
        fn save(x: u64) void {
            result = x;
        }
    };
    const sub = z.pipe(.{ z.map(H.widen), z.filter(H.keep) });
    const p = z.pipe(.{ sub, z.take(2), z.fold(0, H.sum), z.forEach(H.save) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3, 4, 5 }), .{});
    try std.testing.expectEqual(6, H.result);
    try std.testing.expectEqual(4, H.calls);
    try p.run(z.fromSlice(&[_]u32{ 10, 12, 14 }), .{});
    try std.testing.expectEqual(22, H.result);
    try std.testing.expectEqual(6, H.calls);
}

test "take zero and an empty source both flush the downstream fold once" {
    const H = struct {
        var results: usize = 0;
        fn save(x: u64) void {
            if (x != 42) @panic("unexpected seed");
            results += 1;
        }
    };
    const p = z.pipe(.{ z.take(0), z.fold(42, add), z.forEach(H.save) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2 }), .{});
    try p.run(z.fromSlice(&[_]u32{}), .{});
    try std.testing.expectEqual(2, H.results);
}

test "flatten handles arrays and slices, and stops inside a row" {
    const H = struct {
        var result: u64 = 0;
        fn save(x: u64) void {
            result = x;
        }
    };
    const rows = [_][2]u32{ .{ 1, 2 }, .{ 3, 4 } };
    const slices = [_][]const u32{ &rows[1], &rows[0] };
    const refs = [_]*const [2]u32{ &rows[0], &rows[1] };
    const p = z.pipe(.{ z.flatten(), z.take(3), z.fold(0, add), z.forEach(H.save) });
    try p.run(z.fromSlice(&rows), .{});
    try std.testing.expectEqual(6, H.result);
    try p.run(z.fromSlice(&slices), .{});
    try std.testing.expectEqual(8, H.result);
    try p.run(z.fromSlice(&refs), .{});
    try std.testing.expectEqual(6, H.result);
    try p.run(z.fromSlice(&[_][0]u32{.{}}), .{});
    try std.testing.expectEqual(0, H.result);
}

test "generic callbacks and optional null items" {
    const H = struct {
        var received: usize = 0;
        fn identity(x: anytype) @TypeOf(x) {
            return x;
        }
        fn absent(x: ?u32) bool {
            return x == null;
        }
        fn count(_: ?u32) void {
            received += 1;
        }
    };
    const values = [_]?u32{ null, 1, null };
    try z.pipe(.{ z.map(H.identity), z.filter(H.absent), z.forEach(H.count) }).run(z.fromSlice(&values), .{});
    try std.testing.expectEqual(2, H.received);
}

test "a downstream stop suppresses an pending upstream flush" {
    const H = struct {
        var flushed = false;
        pub fn apply(_: *@This(), item: u32) z.Emit(u32) {
            return .{ .one = item };
        }
        pub fn flush(_: *@This()) z.Emit(u32) {
            flushed = true;
            return .skip;
        }
        fn discard(_: u32) void {}
    };
    try z.pipe(.{ z.transform(H), z.take(1), z.forEach(H.discard) }).run(z.fromSlice(&[_]u32{1}), .{});
    try std.testing.expect(!H.flushed);
}

test "a flush can stop the chain and still flush the next fold" {
    const H = struct {
        var total: u64 = 0;
        fn sum(a: u64, b: u64) u64 {
            return a + b;
        }
        fn save(x: u64) void {
            total += x;
        }
    };
    const p = z.pipe(.{ z.fold(0, add), z.take(1), z.fold(10, H.sum), z.forEach(H.save) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2 }), .{});
    try std.testing.expectEqual(13, H.total);
}

test "a stop inside nested batches wins over the outer last" {
    const H = struct {
        var result: u64 = 0;
        fn save(x: u64) void {
            result = x;
        }
    };
    const rows = [_][2][2]u32{ .{ .{ 1, 2 }, .{ 3, 4 } }, .{ .{ 5, 6 }, .{ 7, 8 } } };
    const p = z.pipe(.{ z.take(1), z.flatten(), z.flatten(), z.take(3), z.fold(0, add), z.forEach(H.save) });
    try p.run(z.fromSlice(&rows), .{});
    try std.testing.expectEqual(6, H.result);
}

test "a stopped source stays stopped and the fold flushes after the source returns" {
    const Counter = struct {
        pub const Item = u32;
        var sent: u32 = 0;
        var after_stop: z.Flow = .more;
        var before_close: u64 = 0;

        pub fn run(_: @This(), out: anytype) void {
            while (sent < 5) {
                sent += 1;
                if (out.push(sent) == .done) break;
            }
            after_stop = out.push(42);
            before_close = total;
        }

        var total: u64 = 0;
        fn save(x: u64) void {
            total += x;
        }
    };
    const p = z.pipe(.{ z.take(2), z.fold(0, add), z.forEach(Counter.save) });
    try p.run(Counter{}, .{});
    try std.testing.expectEqual(2, Counter.sent);
    try std.testing.expectEqual(.done, Counter.after_stop);
    try std.testing.expectEqual(0, Counter.before_close);
    try std.testing.expectEqual(3, Counter.total);
}

test "last before flatten delivers the entire final batch" {
    const H = struct {
        var result: u64 = 0;
        fn save(x: u64) void {
            result = x;
        }
    };
    const rows = [_][3]u32{ .{ 1, 2, 3 }, .{ 4, 5, 6 } };
    const p = z.pipe(.{ z.take(1), z.flatten(), z.fold(0, add), z.forEach(H.save) });
    try p.run(z.fromSlice(&rows), .{});
    try std.testing.expectEqual(6, H.result);
}

test "map and flatten expand each item into a pair and stop inside the next pair" {
    const H = struct {
        fn pair(x: u32) [2]u32 {
            return .{ x, x + 10 };
        }
        var result: u64 = 0;
        fn save(x: u64) void {
            result = x;
        }
    };
    const p = z.pipe(.{ z.map(H.pair), z.flatten(), z.take(3), z.fold(0, add), z.forEach(H.save) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{});
    try std.testing.expectEqual(14, H.result);
}

test "fold emits one array on close and flatten expands it" {
    const H = struct {
        fn lastTwo(pair: [2]u32, x: u32) [2]u32 {
            return .{ pair[1], x };
        }
        var result: u64 = 0;
        fn save(x: u64) void {
            result = x;
        }
    };
    const p = z.pipe(.{ z.fold([2]u32{ 0, 0 }, H.lastTwo), z.flatten(), z.fold(0, add), z.forEach(H.save) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{});
    try std.testing.expectEqual(5, H.result);
}

test "a reused child has independent state at each position" {
    const H = struct {
        var received: u64 = 0;
        fn sum(a: u64, b: u64) u64 {
            return a + b;
        }
        fn save(x: u64) void {
            received += x;
        }
    };
    const child = z.pipe(.{ z.take(2), z.fold(10, H.sum) });
    const p = z.pipe(.{ child, z.pipe(.{ child, z.forEach(H.save) }) });
    try p.run(z.fromSlice(&[_]u64{ 1, 2, 3 }), .{});
    try std.testing.expectEqual(23, H.received);
}

test "a single stage is a runnable pipe" {
    const H = struct {
        var received: u32 = 0;
        fn save(x: u32) void {
            received += x;
        }
    };
    try z.forEach(H.save).run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{});
    try std.testing.expectEqual(6, H.received);
}

test "a stop in a sibling group suppresses an earlier flush but flushes both later folds" {
    const H = struct {
        var result: u64 = 0;
        pub fn apply(_: *@This(), x: u32) z.Emit(u32) {
            return .{ .one = x };
        }
        pub fn flush(_: *@This()) z.Emit(u32) {
            @panic("an earlier stage was already closed");
        }
        fn plus(a: u64, b: u64) u64 {
            return a + b;
        }
        fn save(x: u64) void {
            result += x;
        }
    };
    const before = z.pipe(.{ z.transform(H), z.map(square) });
    const middle = z.pipe(.{ z.pipe(.{z.take(2)}), z.fold(5, add) });
    const after = z.pipe(.{ z.fold(10, H.plus), z.forEach(H.save) });
    try z.pipe(.{ before, middle, after }).run(z.fromSlice(&[_]u32{ 2, 3, 4 }), .{});
    try std.testing.expectEqual(28, H.result);
}

test "a flattened group stops inside a row when a sibling stops" {
    const H = struct {
        var result: u64 = 0;
        fn save(x: u64) void {
            result += x;
        }
    };
    const rows = [_][3]u32{ .{ 1, 2, 3 }, .{ 4, 5, 6 } };
    const before = z.pipe(.{ z.take(1), z.pipe(.{z.flatten()}) });
    const after = z.pipe(.{ z.take(2), z.pipe(.{ z.fold(0, add), z.forEach(H.save) }) });
    try z.pipe(.{ before, after }).run(z.fromSlice(&rows), .{});
    try std.testing.expectEqual(3, H.result);
}

test "an early stop inside the first child leaves both folds due exactly once" {
    const H = struct {
        var sum: u64 = 0;
        fn plus(a: u64, b: u64) u64 {
            return a + b;
        }
        fn save(x: u64) void {
            sum += x;
        }
    };
    const child = z.pipe(.{ z.take(1), z.fold(10, add) });
    const p = z.pipe(.{ child, z.fold(100, H.plus), z.forEach(H.save) });
    const source = z.fromSlice(&[_]u32{ 2, 3 });
    try p.run(source, .{});
    try std.testing.expectEqual(112, H.sum);
}

test "flushing one child can advance the stop into a later sibling" {
    const H = struct {
        var result: u64 = 0;
        pub fn apply(_: *@This(), x: u64) z.Emit(u64) {
            return .{ .one = x };
        }
        pub fn flush(_: *@This()) z.Emit(u64) {
            @panic("the second stop must suppress this flush");
        }
        fn plus(a: u64, b: u64) u64 {
            return a + b;
        }
        fn save(x: u64) void {
            result += x;
        }
    };
    const before = z.pipe(.{ z.take(1), z.fold(2, add) });
    const after = z.pipe(.{ z.take(1), z.fold(10, H.plus) });
    const p = z.pipe(.{ before, z.transform(H), after, z.forEach(H.save) });
    try p.run(z.fromSlice(&[_]u32{ 5, 6 }), .{});
    try std.testing.expectEqual(17, H.result);
}

test "a transform can flush with skip, end or a final row" {
    const H = struct {
        const Row = [2]u32;
        var final: z.Emit(Row) = .skip;
        var total: u64 = 0;
        var saves: usize = 0;

        pub fn apply(_: *@This(), _: u32) z.Emit(Row) {
            return .skip;
        }

        pub fn flush(_: *@This()) z.Emit(Row) {
            return final;
        }

        fn save(x: u64) void {
            total += x;
            saves += 1;
        }
    };
    const p = z.pipe(.{ z.transform(H), .{ z.flatten(), z.fold(10, add) }, z.forEach(H.save) });
    const source = z.fromSlice(&[_]u32{});
    try p.run(source, .{});
    H.final = .end;
    try p.run(source, .{});
    H.final = .{ .last = .{ 1, 2 } };
    try p.run(source, .{});
    try std.testing.expectEqual(3, H.saves);
    try std.testing.expectEqual(33, H.total);
}

test "a custom terminal flushes after the final item exactly once" {
    const Sink = struct {
        value: u64 = 0,
        var total: u64 = 0;
        var calls: usize = 0;

        pub fn apply(self: *@This(), x: u64) void {
            self.value = x;
        }

        pub fn flush(self: *@This()) void {
            total += self.value;
            calls += 1;
        }
    };
    const p = z.pipe(.{ z.fold(4, add), z.transform(Sink) });
    try p.run(z.fromSlice(&[_]u32{ 2, 3 }), .{});
    try std.testing.expectEqual(9, Sink.total);
    try std.testing.expectEqual(1, Sink.calls);
}

test "a typed handler consumes error items before the fold" {
    const H = struct {
        var result: u64 = 0;
        fn parse(x: u32) error{Zero}!u32 {
            if (x == 0) return error.Zero;
            return x;
        }
        fn recover(x: error{Zero}!u32) u32 {
            return x catch 10;
        }
        fn save(x: u64) void {
            result = x;
        }
    };
    const p = z.pipe(.{ z.map(H.parse), z.map(H.recover), z.fold(0, add), z.forEach(H.save) });
    try p.run(z.fromSlice(&[_]u32{ 1, 0, 3 }), .{});
    try std.testing.expectEqual(14, H.result);
}

test "each run gives a mutable source its own cursor" {
    const Counter = struct {
        pub const Item = u32;
        cursor: u32 = 0,

        pub fn run(self: *@This(), out: anytype) void {
            while (self.cursor < 5) {
                self.cursor += 1;
                if (out.push(self.cursor) == .done) break;
            }
        }

        var total: u64 = 0;
        fn save(x: u64) void {
            total = x;
        }
    };
    const source = Counter{};
    const p = z.pipe(.{ z.take(2), z.fold(0, add), z.forEach(Counter.save) });
    for (0..2) |_| {
        try p.run(source, .{});
        try std.testing.expectEqual(3, Counter.total);
    }
}

test "each pipe variant can run as an open pipe instance" {
    const Out = struct {
        sum: u64 = 0,

        pub fn push(self: *@This(), item: u64) z.Flow {
            self.sum += item;
            return .more;
        }
    };
    const group = z.pipe(.{ z.map(square), z.take(2), z.fold(0, add) });
    const Group = group.Instance(u32);
    try std.testing.expect(Group.Output == u64);

    var out: Out = .{};
    var instance: Group = .init(&z.empty_di);
    try std.testing.expectEqual(.more, instance.push(2, &out));
    try std.testing.expectEqual(.done, instance.push(3, &out));
    try std.testing.expectEqual(0, out.sum);
    instance.close(.done, &out);
    try std.testing.expectEqual(13, out.sum);

    try std.testing.expectEqual(@sizeOf(u64), @sizeOf(z.fold(0, add).Instance(u32)));

    var map: z.map(square).Instance(u32) = .init(&z.empty_di);
    try std.testing.expectEqual(0, @sizeOf(@TypeOf(map)));
    try std.testing.expectEqual(.more, map.push(4, &out));
    map.close(.more, &out);
    try std.testing.expectEqual(29, out.sum);

    var flatten: z.flatten().Instance([2]u32) = .init(&z.empty_di);
    try std.testing.expectEqual(0, @sizeOf(@TypeOf(flatten)));
    try std.testing.expectEqual(.more, flatten.push(.{ 1, 2 }, &out));
    flatten.close(.more, &out);
    try std.testing.expectEqual(32, out.sum);
}

test "a bare transform uses the last push result to decide whether to flush" {
    const H = struct {
        pub fn apply(_: *@This(), x: u32) z.Emit(u32) {
            return switch (x) {
                0 => .end,
                1 => .{ .last = x },
                else => .{ .one = x },
            };
        }

        pub fn flush(_: *@This()) z.Emit(u32) {
            return .{ .one = 10 };
        }
    };
    const Out = struct {
        sum: u32 = 0,

        pub fn push(self: *@This(), x: u32) z.Flow {
            self.sum += x;
            return if (x == 2) .done else .more;
        }
    };
    const Instance = z.transform(H).Instance(u32);
    // End, last, downstream stop, then an open receiver.
    for ([_]u32{ 0, 1, 2, 3 }, [_]u32{ 0, 1, 2, 13 }) |item, expected| {
        var stage: Instance = .init(&z.empty_di);
        var out: Out = .{};
        const flow = stage.push(item, &out);
        stage.close(flow, &out);
        try std.testing.expectEqual(expected, out.sum);
    }

    var empty: Instance = .init(&z.empty_di);
    var out: Out = .{};
    empty.close(.more, &out);
    try std.testing.expectEqual(10, out.sum);
}

test "an open pipe respects a downstream stop during push" {
    const Out = struct {
        received: u32 = 0,

        pub fn push(self: *@This(), item: u32) z.Flow {
            self.received += item;
            return .done;
        }
    };
    const group = z.pipe(.{ z.flatten(), z.map(square) });
    var instance: group.Instance([2]u32) = .init(&z.empty_di);
    var out: Out = .{};
    try std.testing.expectEqual(.done, instance.push(.{ 2, 3 }, &out));
    try std.testing.expectEqual(.done, instance.push(.{ 4, 5 }, &out));
    instance.close(.done, &out);
    try std.testing.expectEqual(4, out.received);
}

test "a manual root stops early and flushes its downstream fold on close" {
    const H = struct {
        var result: ?u64 = null;

        fn save(x: u64) void {
            result = x;
        }
    };
    const p = z.pipe(.{ z.take(2), z.fold(10, add), z.forEach(H.save) });
    var root = p.asRoot(u32, &z.empty_di);

    try std.testing.expectEqual(.more, root.push(2));
    try std.testing.expectEqual(.done, root.push(3));
    try std.testing.expectEqual(null, H.result);
    root.close();
    try std.testing.expectEqual(15, H.result.?);
}

test "manual roots from the same pipe keep independent state" {
    const H = struct {
        var results: [3]u64 = undefined;
        var count: usize = 0;

        fn save(x: u64) void {
            results[count] = x;
            count += 1;
        }
    };
    const p = z.pipe(.{ z.fold(1, add), z.forEach(H.save) });
    var a = p.asRoot(u32, &z.empty_di);
    var b = p.asRoot(u32, &z.empty_di);
    var empty = p.asRoot(u32, &z.empty_di);

    try std.testing.expectEqual(.more, a.push(2));
    try std.testing.expectEqual(.more, b.push(7));
    empty.close();
    b.close();
    try std.testing.expectEqual(.more, a.push(3));
    a.close();

    try std.testing.expectEqual(3, H.count);
    try std.testing.expectEqualSlices(u64, &.{ 1, 8, 6 }, &H.results);
}

test "a single terminal transform can be driven manually" {
    const Sink = struct {
        total: u32 = 0,
        var result: ?u32 = null;

        pub fn apply(self: *@This(), item: u32) void {
            self.total += item;
        }

        pub fn flush(self: *@This()) void {
            result = self.total;
        }
    };
    var root = z.transform(Sink).asRoot(u32, &z.empty_di);
    try std.testing.expectEqual(.more, root.push(5));
    try std.testing.expectEqual(null, Sink.result);
    root.close();
    try std.testing.expectEqual(5, Sink.result.?);
}

test "terminal branch visits live paths in order and stops after the last" {
    const H = struct {
        var log: [4]u32 = undefined;
        var n: usize = 0;
        fn record(x: u32) void {
            log[n] = x;
            n += 1;
        }
    };
    const right = z.pipe(.{ z.take(3), z.forEach(H.record) });
    const b = z.branch(.{ .{ z.take(1), z.map(square), z.forEach(H.record) }, right });
    var root = b.asRoot(u32, &z.empty_di);
    try std.testing.expectEqual(.more, root.push(2));
    try std.testing.expectEqual(.more, root.push(3));
    try std.testing.expectEqual(.done, root.push(4));
    root.close();
    try std.testing.expectEqualSlices(u32, &.{ 4, 2, 3, 4 }, &H.log);
}

test "a branch in a sequence flushes every stopped path in order on close" {
    const H = struct {
        var results: [2]u64 = undefined;
        var count: usize = 0;
        fn record(x: u64) void {
            results[count] = x;
            count += 1;
        }
    };
    const total = z.pipe(.{ z.fold(0, add), z.forEach(H.record) });
    const b = z.branch(.{ .{ z.take(2), total }, .{ z.take(1), total } });
    const p = z.pipe(.{ z.map(square), b });
    var root = p.asRoot(u32, &z.empty_di);
    try std.testing.expectEqual(.more, root.push(2));
    try std.testing.expectEqual(.done, root.push(3));
    try std.testing.expectEqual(0, H.count);
    root.close();
    try std.testing.expectEqual(2, H.count);
    try std.testing.expectEqualSlices(u64, &.{ 13, 4 }, &H.results);
}

test "nested branches own fresh roots and flush empty folds" {
    const H = struct {
        var sum: u64 = 0;
        fn record(x: u64) void {
            sum += x;
        }
    };
    const path = z.pipe(.{ z.fold(1, add), z.forEach(H.record) });
    const p = z.branch(.{ path, z.branch(.{ path, path }) });
    try p.run(z.fromSlice(&[_]u32{}), .{});
    try std.testing.expectEqual(3, H.sum);
    try p.run(z.fromSlice(&[_]u32{ 2, 3 }), .{});
    try std.testing.expectEqual(21, H.sum);
}

test "same type paths forward unwrapped values in declaration order" {
    const H = struct {
        var log: [4]u32 = undefined;
        var n: usize = 0;
        var observed: usize = 0;
        fn double(x: u32) u32 {
            return x * 2;
        }
        fn even(x: u32) bool {
            return x % 2 == 0;
        }
        fn audit(_: u32) void {
            observed += 1;
        }
        fn record(x: u32) void {
            log[n] = x;
            n += 1;
        }
    };
    const b = z.branch(.{ z.map(H.double), z.forEach(H.audit), z.filter(H.even) });
    try std.testing.expect(b.Instance(u32).Output == u32);
    try z.pipe(.{ b, z.forEach(H.record) }).run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{});
    try std.testing.expectEqual(3, H.observed);
    try std.testing.expectEqualSlices(u32, &.{ 2, 4, 2, 6 }, &H.log);
}

test "a local sink keeps receiving after its emitting sibling stops" {
    const H = struct {
        var logged: u32 = 0;
        var forwarded: u64 = 0;

        fn log(x: u32) void {
            logged += x;
        }
        fn double(x: u32) u64 {
            return @as(u64, x) * 2;
        }
        fn save(x: u64) void {
            forwarded += x;
        }
    };
    const b = z.branch(.{ z.forEach(H.log), .{ z.take(1), z.map(H.double) } });
    try std.testing.expect(b.Instance(u32).Output == u64);

    try z.pipe(.{ b, z.forEach(H.save) }).run(z.fromSlice(&[_]u32{ 3, 4 }), .{});
    try std.testing.expectEqual(7, H.logged);
    try std.testing.expectEqual(6, H.forwarded);
}

test "two early paths flush in order at close and the shared fold flushes once" {
    const H = struct {
        var result: u64 = 0;
        var calls: usize = 0;
        fn append(a: u64, x: u64) u64 {
            return a * 10 + x;
        }
        fn save(x: u64) void {
            result = x;
            calls += 1;
        }
    };
    const b = z.branch(.{ .{ z.take(2), z.fold(0, add) }, .{ z.take(1), z.fold(0, add) } });
    const p = z.pipe(.{ b, z.fold(0, H.append), z.forEach(H.save) });
    var root = p.asRoot(u32, &z.empty_di);
    try std.testing.expectEqual(.more, root.push(2));
    try std.testing.expectEqual(.done, root.push(3));
    try std.testing.expectEqual(0, H.calls);
    root.close();
    try std.testing.expectEqual(52, H.result);
    try std.testing.expectEqual(1, H.calls);
}

test "a shared stop ends the current broadcast immediately" {
    const H = struct {
        var seen: u32 = 0;
        fn fail(_: u32) u32 {
            @panic("later sibling ran");
        }
        fn save(x: u32) void {
            seen += x;
        }
    };
    const b = z.branch(.{ z.map(square), z.map(H.fail) });
    try z.pipe(.{ b, z.take(1), z.forEach(H.save) }).run(z.fromSlice(&[_]u32{ 2, 3 }), .{});
    try std.testing.expectEqual(4, H.seen);
}

test "a shared stop during close skips later emitters" {
    const H = struct {
        var seen: u64 = 0;
        fn fail(_: u64) u64 {
            @panic("later sibling flushed");
        }
        fn save(x: u64) void {
            seen += x;
        }
    };
    const b = z.branch(.{ z.fold(1, add), .{ z.fold(2, add), z.map(H.fail) } });
    try z.pipe(.{ b, z.take(1), z.forEach(H.save) }).run(z.fromSlice(&[_]u32{}), .{});
    try std.testing.expectEqual(1, H.seen);
}

const Stat = union(enum) {
    sum: u64,
    count: u32,

    fn total(x: u64) Stat {
        return .{ .sum = x };
    }
    fn size(x: u32) Stat {
        return .{ .count = x };
    }
};
fn countItems(n: u32, _: u32) u32 {
    return n + 1;
}

test "different final types join through a named union using ordinary maps" {
    const H = struct {
        var stats: [2]Stat = undefined;
        var n: usize = 0;
        fn save(stat: Stat) void {
            stats[n] = stat;
            n += 1;
        }
    };
    const b = z.branch(.{
        .{ z.fold(0, add), z.map(Stat.total) },
        .{ z.fold(0, countItems), z.map(Stat.size) },
    });
    try std.testing.expect(b.Instance(u32).Output == Stat);
    try z.pipe(.{ b, z.forEach(H.save) }).run(z.fromSlice(&[_]u32{ 2, 3, 4 }), .{});
    try std.testing.expectEqual(2, H.n);
    try std.testing.expectEqual(9, H.stats[0].sum);
    try std.testing.expectEqual(3, H.stats[1].count);
}

test "nested joins flush on empty input and restart independently" {
    const H = struct {
        var sum: u64 = 0;
        fn save(x: u64) void {
            sum += x;
        }
    };
    const child = z.branch(.{ z.fold(1, add), z.fold(2, add) });
    const p = z.pipe(.{ z.branch(.{ child, child }), z.forEach(H.save) });
    try p.run(z.fromSlice(&[_]u32{}), .{});
    try std.testing.expectEqual(6, H.sum);
    try p.run(z.fromSlice(&[_]u32{ 2, 3 }), .{});
    try std.testing.expectEqual(32, H.sum);
}

test "named branches infer a tagged union of the two final result types" {
    const b = z.branch(.{
        .sum = z.fold(0, add),
        .count = z.fold(0, countItems),
    });
    const StatResult = b.Instance(u32).Output.?;
    try std.testing.expect(@FieldType(StatResult, "sum") == u64);
    try std.testing.expect(@FieldType(StatResult, "count") == u32);
    const H = struct {
        var stats: [2]StatResult = undefined;
        var n: usize = 0;
        fn save(stat: StatResult) void {
            stats[n] = stat;
            n += 1;
        }
    };
    try z.pipe(.{ b, z.forEach(H.save) }).run(z.fromSlice(&[_]u32{ 2, 3, 4 }), .{});
    try std.testing.expectEqual(2, H.n);
    try std.testing.expectEqual(9, H.stats[0].sum);
    try std.testing.expectEqual(3, H.stats[1].count);
}

test "names preserve the path even when both values have type u32" {
    const H = struct {
        var sum: u32 = 0;
        fn save(s: anytype) void {
            sum += switch (s) {
                .original => |x| x,
                .squared => |x| x * 10,
            };
        }
    };
    const b = z.branch(.{ .original = z.take(1), .squared = .{ z.map(square), z.take(2) } });
    try z.pipe(.{ b, z.forEach(H.save) }).run(z.fromSlice(&[_]u32{ 2, 3, 4 }), .{});
    try std.testing.expectEqual(132, H.sum);
}

test "a downstream stop still flushes terminal paths inside an earlier rejoining sibling" {
    const H = struct {
        var sum: ?u64 = null;
        fn save(x: u64) void {
            sum = x;
        }
        fn ignore(_: u32) void {}
        fn none(_: u32) bool {
            return false;
        }
    };
    const inner = z.branch(.{ .{ z.fold(0, add), z.forEach(H.save) }, z.filter(H.none) });
    const outer = z.branch(.{ .{ z.map(square), inner }, z.map(square) });
    try z.pipe(.{ outer, z.take(1), z.forEach(H.ignore) }).run(z.fromSlice(&[_]u32{ 2, 3 }), .{});
    try std.testing.expectEqual(@as(?u64, 4), H.sum);
}

test "an early fold rejoins at close even while another path keeps emitting" {
    const H = struct {
        var log: [4]u32 = undefined;
        var n: usize = 0;
        fn plus(x: u32, y: u32) u32 {
            return x + y;
        }
        fn save(x: u32) void {
            log[n] = x;
            n += 1;
        }
    };
    const b = z.branch(.{ .{ z.take(2), z.fold(0, H.plus) }, z.map(square) });
    const p = z.pipe(.{ b, z.forEach(H.save) });
    try p.run(z.fromSlice(&[_]u32{ 1, 2, 3 }), .{});
    try std.testing.expectEqual(4, H.n);
    try std.testing.expectEqualSlices(u32, &.{ 1, 4, 9, 3 }, &H.log);
}

test "an emitter that returned last or end has no pending flush" {
    const H = struct {
        var total: u32 = 0;

        pub fn apply(_: *@This(), x: u32) z.Emit(u32) {
            return if (x == 0) .end else .{ .last = x };
        }
        pub fn flush(_: *@This()) z.Emit(u32) {
            @panic("stopped emitter was flushed");
        }
        fn save(x: u32) void {
            total += x;
        }
    };
    const single = z.transform(H);
    const fork = z.branch(.{ single, z.map(square) });
    try z.pipe(.{ single, z.forEach(H.save) }).run(z.fromSlice(&[_]u32{ 2, 3 }), .{});
    try z.pipe(.{ fork, z.forEach(H.save) }).run(z.fromSlice(&[_]u32{ 0, 3 }), .{});
    try std.testing.expectEqual(11, H.total);
}

test "a stop during close preserves a nested sink and suppresses its emitting sibling" {
    const H = struct {
        var shared: u64 = 0;
        var local: u64 = 0;

        fn saveShared(x: u64) void {
            shared += x;
        }
        fn saveLocal(x: u64) void {
            local += x;
        }
        fn fail(_: u64) u64 {
            @panic("closed path emitted");
        }
    };
    const inner = z.branch(.{
        .{ z.fold(10, add), z.forEach(H.saveLocal) },
        .{ z.fold(100, add), z.map(H.fail) },
    });
    const outer = z.branch(.{ z.fold(0, add), inner });
    try z.pipe(.{ outer, z.take(1), z.forEach(H.saveShared) }).run(z.fromSlice(&[_]u32{ 2, 3 }), .{});
    try std.testing.expectEqual(5, H.shared);
    try std.testing.expectEqual(15, H.local);
}

const Receiver = struct {
    values: [12]u32 = undefined,
    len: usize = 0,
    limit: usize = 12,

    pub fn push(self: *@This(), x: u32) z.Flow {
        if (self.len >= self.limit) @panic("pushed after done");
        self.values[self.len] = x;
        self.len += 1;
        return if (self.len == self.limit) .done else .more;
    }

    fn items(self: *const @This()) []const u32 {
        return self.values[0..self.len];
    }

    fn add(a: u32, x: u32) u32 {
        return a + x;
    }
};

test "two roots borrow one receiver and flush independently" {
    var out = Receiver{};
    const p = z.fold(7, Receiver.add);
    var a = p.asRootWithReceiver(u32, &z.empty_di, &out);
    var b = p.asRootWithReceiver(u32, &z.empty_di, &out);
    try std.testing.expectEqual(.more, a.push(5));
    a.close();
    try std.testing.expectEqual(.more, b.push(3));
    b.close();
    try std.testing.expectEqualSlices(u32, &.{ 12, 10 }, out.items());
}

test "a receiver can itself be a manual root" {
    var out = Receiver{};
    var downstream = z.fold(3, Receiver.add).asRootWithReceiver(u32, &z.empty_di, &out);
    var upstream = z.pipe(.{ z.take(2), z.fold(1, Receiver.add) }).asRootWithReceiver(u32, &z.empty_di, &downstream);
    try std.testing.expectEqual(.more, upstream.push(10));
    try std.testing.expectEqual(.done, upstream.push(20));
    upstream.close();
    try std.testing.expectEqual(0, out.len);
    downstream.close();
    try std.testing.expectEqualSlices(u32, &.{34}, out.items());
}

test "a receiver stopping a bare transform suppresses its optional flush" {
    const EmitBoth = struct {
        pub fn apply(_: *@This(), x: u32) z.Emit(u32) {
            return .{ .one = x };
        }

        pub fn flush(_: *@This()) z.Emit(u32) {
            return .{ .one = 99 };
        }
    };
    const p = z.transform(EmitBoth);
    var out = Receiver{ .limit = 1 };
    var root = p.asRootWithReceiver(u32, &z.empty_di, &out);
    try std.testing.expectEqual(.done, root.push(42));
    root.close();
    try std.testing.expectEqualSlices(u32, &.{42}, out.items());

    var empty = Receiver{};
    var other = p.asRootWithReceiver(u32, &z.empty_di, &empty);
    other.close();
    try std.testing.expectEqualSlices(u32, &.{99}, empty.items());
}

test "a bare transform returning last or end suppresses its own flush at the root" {
    const Last = struct {
        pub fn apply(_: *@This(), x: u32) z.Emit(u32) {
            return if (x == 0) .end else .{ .last = x };
        }

        pub fn flush(_: *@This()) z.Emit(u32) {
            @panic("stopped producer flushed");
        }
    };
    var out = Receiver{};
    for ([_]u32{ 0, 1 }) |item| {
        var root = z.transform(Last).asRootWithReceiver(u32, &z.empty_di, &out);
        try std.testing.expectEqual(.done, root.push(item));
        root.close();
    }
    try std.testing.expectEqualSlices(u32, &.{1}, out.items());
}

test "a receiver can stop the join while its first path is flushing" {
    const first = z.fold(1, Receiver.add);
    const second = z.fold(2, Receiver.add);
    const p = z.branch(.{ first, second });
    var out = Receiver{ .limit = 1 };
    var root = p.asRootWithReceiver(u32, &z.empty_di, &out);
    try std.testing.expectEqual(.more, root.push(10));
    root.close();
    try std.testing.expectEqualSlices(u32, &.{11}, out.items());
}

test "a bound route shares dependencies and stops a broadcast inside a flattened row" {
    const Scale = struct {
        min: u32,

        fn select(self: @This(), x: u32) bool {
            return x >= self.min;
        }

        fn double(x: u32) u32 {
            return 2 * x;
        }
    };
    const both = z.branch(.{ z.map(Scale.double), z.take(3) });
    const route = z.route(.{ z.when(Scale.select, both), z.otherwise(z.take(1)) });
    const p = z.pipe(.{ z.flatten(), route });
    const deps = .{Scale{ .min = 3 }};
    const di: z.DI(@TypeOf(deps)) = .init(deps);
    var out = Receiver{ .limit = 4 };
    var root = p.asRootWithReceiver([5]u32, &di, &out);
    try std.testing.expectEqual(.done, root.push(.{ 1, 2, 3, 4, 5 }));
    root.close();
    try std.testing.expectEqualSlices(u32, &.{ 1, 6, 3, 8 }, out.items());
}

test "a terminated root has the same layout as its instance" {
    const H = struct {
        fn sink(_: u32) void {}
    };
    inline for (.{ z.forEach(H.sink), z.pipe(.{ z.take(2), z.forEach(H.sink) }) }) |p| {
        const Root = @TypeOf(p.asRoot(u32, &z.empty_di));
        try std.testing.expectEqual(@sizeOf(p.Instance(u32)), @sizeOf(Root));
        try std.testing.expectEqual(@alignOf(p.Instance(u32)), @alignOf(Root));
    }
}
