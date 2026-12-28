const std = @import("std");
const z = @import("zrx_test").zrx;

fn square(x: u32) u32 {
    return x * x;
}

fn add(sum: u64, x: u32) u64 {
    return sum + x;
}

test "root aliases and namespaced operators build the same stream type" {
    const H = struct {
        var result: u64 = 0;
        fn save(x: u64) void {
            result = x;
        }
    };
    const flat = z.pipe(.{ z.map(square), z.take(2), z.fold(0, add), z.forEach(H.save) });
    const qualified: type = z.core.pipe(.{
        z.ops.map(square), z.ops.take(2), z.ops.fold(0, add), z.ops.forEach(H.save),
    });
    try std.testing.expect(flat == qualified);
    try z.core.run(qualified, z.range(u32, 1, 5));
    try std.testing.expectEqual(5, H.result);
}

test "custom operators can check error items without exposing core internals" {
    const Item = error{Bad}!u8;
    const H = struct {
        fn consume(_: Item) void {}
    };
    const Callback = z.core.Bound(H.consume, 1);
    comptime z.core.assert.handled(Item, Callback.inputs[0]);
    comptime z.core.assert.handled(u8, null);
    try std.testing.expect(!@hasDecl(z.core, "types"));
    try std.testing.expect(!@hasDecl(z, "assert"));
    inline for (.{ "resource", "binding", "terminated" }) |name| {
        try std.testing.expect(!@hasDecl(z.core.assert, name));
    }
}

test "the public core keeps borrowed receivers internal" {
    inline for (.{ "InstanceOf", "ReceiverOf", "End", "Root" }) |name| {
        try std.testing.expect(!@hasDecl(z.core, name));
        try std.testing.expect(!@hasDecl(z, name));
    }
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
    try z.run(p, z.fromSlice(&[_]u32{ 1, 2, 3, 4, 5 }));
    try std.testing.expectEqual(6, H.result);
    try std.testing.expectEqual(4, H.calls);
    try z.run(p, z.fromSlice(&[_]u32{ 10, 12, 14 }));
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
    try z.run(p, z.fromSlice(&[_]u32{ 1, 2 }));
    try z.run(p, z.fromSlice(&[_]u32{}));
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
    try z.run(p, z.fromSlice(&rows));
    try std.testing.expectEqual(6, H.result);
    try z.run(p, z.fromSlice(&slices));
    try std.testing.expectEqual(8, H.result);
    try z.run(p, z.fromSlice(&refs));
    try std.testing.expectEqual(6, H.result);
    try z.run(p, z.fromSlice(&[_][0]u32{.{}}));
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
    try z.run(z.pipe(.{ z.map(H.identity), z.filter(H.absent), z.forEach(H.count) }), z.fromSlice(&values));
    try std.testing.expectEqual(2, H.received);
}

test "a downstream stop suppresses a pending upstream flush" {
    const H = struct {
        var flushed = false;

        stopped: bool = false,
        pub fn push(ctx: anytype, item: u32) z.Flow {
            const flow = emit(ctx, item);
            ctx.state.stopped = flow == .done;
            return flow;
        }
        fn emit(ctx: anytype, item: u32) z.Flow {
            const out = ctx.dest;
            return out.push(item);
        }
        pub fn flush(ctx: anytype) void {
            if (ctx.state.stopped) return;
            flushed = true;
        }

        fn discard(_: u32) void {}
    };
    try z.run(z.pipe(.{ z.Stream(H), z.take(1), z.forEach(H.discard) }), z.fromSlice(&[_]u32{1}));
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
    try z.run(p, z.fromSlice(&[_]u32{ 1, 2 }));
    try std.testing.expectEqual(13, H.total);
}

test "a stop inside nested batches reaches the outer take" {
    const H = struct {
        var result: u64 = 0;
        fn save(x: u64) void {
            result = x;
        }
    };
    const rows = [_][2][2]u32{ .{ .{ 1, 2 }, .{ 3, 4 } }, .{ .{ 5, 6 }, .{ 7, 8 } } };
    const p = z.pipe(.{ z.take(1), z.flatten(), z.flatten(), z.take(3), z.fold(0, add), z.forEach(H.save) });
    try z.run(p, z.fromSlice(&rows));
    try std.testing.expectEqual(6, H.result);
}

test "the source stops on done and the fold flushes after the source returns" {
    const Counter = struct {
        pub const Item = u32;
        var sent: u32 = 0;
        var before_close: u64 = 0;

        pub fn run(_: @This(), ctx: anytype) void {
            while (sent < 5) {
                sent += 1;
                if (ctx.push(sent) == .done) break;
            }
            before_close = total;
        }

        var total: u64 = 0;
        fn save(x: u64) void {
            total += x;
        }
    };
    const p = z.pipe(.{ z.take(2), z.fold(0, add), z.forEach(Counter.save) });
    try z.run(p, Counter{});
    try std.testing.expectEqual(2, Counter.sent);
    try std.testing.expectEqual(0, Counter.before_close);
    try std.testing.expectEqual(3, Counter.total);
}

test "take before flatten delivers the entire final batch" {
    const H = struct {
        var result: u64 = 0;
        fn save(x: u64) void {
            result = x;
        }
    };
    const rows = [_][3]u32{ .{ 1, 2, 3 }, .{ 4, 5, 6 } };
    const p = z.pipe(.{ z.take(1), z.flatten(), z.fold(0, add), z.forEach(H.save) });
    try z.run(p, z.fromSlice(&rows));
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
    try z.run(p, z.fromSlice(&[_]u32{ 1, 2, 3 }));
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
    try z.run(p, z.fromSlice(&[_]u32{ 1, 2, 3 }));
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
    try z.run(p, z.fromSlice(&[_]u64{ 1, 2, 3 }));
    try std.testing.expectEqual(23, H.received);
}

test "a single stage is a runnable pipe" {
    const H = struct {
        var received: u32 = 0;
        fn save(x: u32) void {
            received += x;
        }
    };
    try z.run(z.forEach(H.save), z.fromSlice(&[_]u32{ 1, 2, 3 }));
    try std.testing.expectEqual(6, H.received);
}

test "a stop in a sibling group suppresses an earlier flush but flushes both later folds" {
    const H = struct {
        var result: u64 = 0;

        stopped: bool = false,
        pub fn push(ctx: anytype, x: u32) z.Flow {
            const flow = emit(ctx, x);
            ctx.state.stopped = flow == .done;
            return flow;
        }
        fn emit(ctx: anytype, x: u32) z.Flow {
            const out = ctx.dest;
            return out.push(x);
        }
        pub fn flush(ctx: anytype) void {
            if (ctx.state.stopped) return;
            @panic("an earlier stage was already closed");
        }

        fn plus(a: u64, b: u64) u64 {
            return a + b;
        }
        fn save(x: u64) void {
            result += x;
        }
    };
    const before = z.pipe(.{ z.Stream(H), z.map(square) });
    const middle = z.pipe(.{ z.pipe(.{z.take(2)}), z.fold(5, add) });
    const after = z.pipe(.{ z.fold(10, H.plus), z.forEach(H.save) });
    try z.run(z.pipe(.{ before, middle, after }), z.fromSlice(&[_]u32{ 2, 3, 4 }));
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
    try z.run(z.pipe(.{ before, after }), z.fromSlice(&rows));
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
    try z.run(p, source);
    try std.testing.expectEqual(112, H.sum);
}

test "flushing one child can advance the stop into a later sibling" {
    const H = struct {
        var result: u64 = 0;

        stopped: bool = false,
        pub fn push(ctx: anytype, x: u64) z.Flow {
            const flow = emit(ctx, x);
            ctx.state.stopped = flow == .done;
            return flow;
        }
        fn emit(ctx: anytype, x: u64) z.Flow {
            const out = ctx.dest;
            return out.push(x);
        }
        pub fn flush(ctx: anytype) void {
            if (ctx.state.stopped) return;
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
    const p = z.pipe(.{ before, z.Stream(H), after, z.forEach(H.save) });
    try z.run(p, z.fromSlice(&[_]u32{ 5, 6 }));
    try std.testing.expectEqual(17, H.result);
}

test "an empty stream can flush zero or one final row" {
    const H = struct {
        const Row = [2]u32;
        var final: ?Row = null;
        var total: u64 = 0;
        var saves: usize = 0;

        pub fn push(_: anytype, _: u32) z.Flow {
            return .more;
        }

        pub fn flush(ctx: anytype) void {
            const out = ctx.dest;
            if (final) |row| _ = out.push(row);
        }

        fn save(x: u64) void {
            total += x;
            saves += 1;
        }
    };
    const p = z.pipe(.{ z.Stream(H), .{ z.flatten(), z.fold(10, add) }, z.forEach(H.save) });
    const source = z.fromSlice(&[_]u32{});
    try z.run(p, source);
    H.final = .{ 1, 2 };
    try z.run(p, source);
    try std.testing.expectEqual(2, H.saves);
    try std.testing.expectEqual(23, H.total);
}

test "a custom terminal cleans up after the final item exactly once" {
    const Sink = struct {
        var total: u64 = 0;
        var calls: usize = 0;

        value: u64 = 0,

        pub fn push(ctx: anytype, x: u64) z.Flow {
            ctx.state.value = x;
            return .more;
        }

        pub fn flush(ctx: anytype) void {
            total += ctx.state.value;
            calls += 1;
        }
    };
    const p = z.pipe(.{ z.fold(4, add), z.Stream(Sink) });
    try z.run(p, z.fromSlice(&[_]u32{ 2, 3 }));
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
    try z.run(p, z.fromSlice(&[_]u32{ 1, 0, 3 }));
    try std.testing.expectEqual(14, H.result);
}

test "each run gives a mutable source its own cursor" {
    const Counter = struct {
        pub const Item = u32;
        cursor: u32 = 0,

        pub fn run(self: *@This(), ctx: anytype) void {
            while (self.cursor < 5) {
                self.cursor += 1;
                if (ctx.push(self.cursor) == .done) break;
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
        try z.run(p, source);
        try std.testing.expectEqual(3, Counter.total);
    }
}

test "plain operators and sequences run directly on pipe types" {
    const Sum = struct {
        var total: u32 = 0;
        fn save(item: u32) void {
            total += item;
        }
    };
    const source = z.fromSlice(&[_]u32{ 2, 3 });
    const sink: type = z.forEach(Sum.save);
    try z.run(sink, source);
    try std.testing.expectEqual(5, Sum.total);

    const ops: struct { type, type } = .{ z.map(square), sink };
    const p: type = z.pipe(ops);
    try std.testing.expect(p == z.pipe(.{ z.map(square), sink }));
    try z.run(p, source);
    try std.testing.expectEqual(18, Sum.total);
}

test "a manual root stops early and flushes its downstream fold on close" {
    const H = struct {
        var result: ?u64 = null;

        fn save(x: u64) void {
            result = x;
        }
    };
    const p = z.pipe(.{ z.take(2), z.fold(10, add), z.forEach(H.save) });
    var stream = p.init(.empty);
    var root = try stream.open();

    try std.testing.expectEqual(.more, root.push(@as(u32, 2)));
    try std.testing.expectEqual(.done, root.push(@as(u32, 3)));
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
    var stream_a = p.init(.empty);
    var a = try stream_a.open();
    var stream_b = p.init(.empty);
    var b = try stream_b.open();
    var stream_empty = p.init(.empty);
    var empty = try stream_empty.open();

    try std.testing.expectEqual(.more, a.push(@as(u32, 2)));
    try std.testing.expectEqual(.more, b.push(@as(u32, 7)));
    empty.close();
    b.close();
    try std.testing.expectEqual(.more, a.push(@as(u32, 3)));
    a.close();

    try std.testing.expectEqual(3, H.count);
    try std.testing.expectEqualSlices(u64, &.{ 1, 8, 6 }, &H.results);
}

test "a single terminal stream can be driven manually" {
    const Sink = struct {
        var result: ?u32 = null;

        total: u32 = 0,

        pub fn push(ctx: anytype, item: u32) z.Flow {
            ctx.state.total += item;
            return .more;
        }

        pub fn flush(ctx: anytype) void {
            result = ctx.state.total;
        }
    };
    var stream = z.Stream(Sink).init(.empty);
    var root = try stream.open();
    try std.testing.expectEqual(0, @sizeOf(@TypeOf(stream)));
    try std.testing.expectEqual(@sizeOf(Sink), @sizeOf(@TypeOf(root.input)));
    try std.testing.expectEqual(.more, root.push(@as(u32, 5)));
    try std.testing.expectEqual(null, Sink.result);
    root.close();
    try std.testing.expectEqual(5, Sink.result.?);
}

test "an explicit stop with or without a final item cancels the flush" {
    const H = struct {
        var total: u32 = 0;

        stopped: bool = false,
        pub fn push(ctx: anytype, x: u32) z.Flow {
            const flow = emit(ctx, x);
            ctx.state.stopped = flow == .done;
            return flow;
        }
        fn emit(ctx: anytype, x: u32) z.Flow {
            const out = ctx.dest;
            if (x != 0) _ = out.push(x);
            return .done;
        }
        pub fn flush(ctx: anytype) void {
            if (ctx.state.stopped) return;
            @panic("stopped emitter was flushed");
        }

        fn save(x: u32) void {
            total += x;
        }
    };
    const p = z.pipe(.{ z.Stream(H), z.forEach(H.save) });
    try z.run(p, z.fromSlice(&[_]u32{ 2, 3 }));
    try z.run(p, z.fromSlice(&[_]u32{ 0, 3 }));
    try std.testing.expectEqual(2, H.total);
}

test "handler flush runs once after the last item" {
    const H = struct {
        var flushed: usize = 0;

        pub fn push(ctx: anytype, item: u32) z.Flow {
            const out = ctx.dest;
            _ = out.push(item);
            return .done;
        }
        pub fn flush(_: anytype) void {
            flushed += 1;
        }

        fn discard(_: u32) void {}
    };
    try z.run(z.pipe(.{ z.Stream(H), z.forEach(H.discard) }), z.fromSlice(&[_]u32{ 1, 2 }));
    try std.testing.expectEqual(1, H.flushed);
}

test "a reused stream specializes at each stage after upstream type changes" {
    const repeat = z.Stream(struct {
        pub fn push(ctx: anytype, item: anytype) z.Flow {
            const out = ctx.dest;
            return out.push([2]@TypeOf(item){ item, item });
        }
    });
    const H = struct {
        var result: [2][2]u8 = undefined;
        fn save(item: [2][2]u8) void {
            result = item;
        }
    };
    try z.run(z.pipe(.{ repeat, repeat, z.forEach(H.save) }), z.fromValue(@as(u8, 7)));
    try std.testing.expectEqual([2][2]u8{ .{ 7, 7 }, .{ 7, 7 } }, H.result);
}
