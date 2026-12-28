//! Public DI behavior. None of these tests reach into the planner.
const std = @import("std");
const z = @import("zrx_test").zrx;
const equal = std.testing.expectEqual;

const Config = struct { factor: u32 };
const Limit = struct { max: u32 };

fn scale(c: Config, x: anytype) @TypeOf(x) {
    return x * c.factor;
}

fn small(limit: Limit, x: u32) bool {
    return x <= limit.max;
}

fn accumulate(c: Config, total: u64, x: u32) u64 {
    return total + x + c.factor;
}

fn save(out: *u64, x: u64) void {
    out.* = x;
}

fn add(out: *u32, x: u32) void {
    out.* += x;
}

test "leading args bind by type, trailing args supply the item and fold state" {
    const p = z.pipe(.{ z.map(scale), z.filter(small), z.fold(7, accumulate), z.forEach(save) });
    const source = z.fromSlice(&[_]u32{ 1, 2, 3, 4 });
    const out = &struct {
        var data: u64 = 0;
    }.data;
    try z.run(z.provide(.{ z.value(out), z.value(Limit{ .max = 6 }), z.value(Config{ .factor = 3 }) }, p), source);
    try equal(22, out.*);
    try z.run(z.provide(.{ z.value(Config{ .factor = 2 }), z.value(out), z.value(Limit{ .max = 6 }) }, p), source);
    try equal(25, out.*);
}

test "nested binding tuples share one scope in provide and using" {
    const out = &struct {
        var data: u32 = 0;
    }.data;
    const group = .{ .{}, .{.{z.value(Config{ .factor = 3 })}}, z.value(Limit{ .max = 7 }) };
    const p = .{ z.map(scale), z.filter(small), z.forEach(add) };
    const input = z.fromSlice(&[_]u32{ 1, 2, 3 });
    try z.run(z.provide(.{ group, z.value(out) }, p), input);
    try equal(9, out.*);
    try z.run(z.provide(.{z.value(out)}, z.using(.{group}, p)), input);
    try equal(18, out.*);
}

test "repeated dependencies share storage and keep their parameter positions" {
    const H = struct {
        fn f(c: Config, l: Limit, same: Config, x: u32) u32 {
            return x * c.factor + l.max + same.factor;
        }
    };
    try equal(@sizeOf(Config) + @sizeOf(Limit), @sizeOf(z.Bound(H.f, 1)));
    try equal(0, @sizeOf(z.Bound(struct {
        fn pure(x: u32) u32 {
            return x;
        }
    }.pure, 1)));
    const sum = &struct {
        var data: u32 = 0;
    }.data;
    const p = z.pipe(.{ z.map(H.f), z.forEach(add) });
    try z.run(z.provide(.{ z.value(Limit{ .max = 5 }), z.value(Config{ .factor = 3 }), z.value(sum) }, p), z.fromSlice(&[_]u32{ 2, 3 }));
    try equal(31, sum.*);
}

test "custom stream binds callbacks and defaults independently of a handler's init" {
    const H = struct {
        apply_scale: z.Bound(scale, 1),
        result: z.Bound(add, 1),
        total: u32 = 9,
        maybe: ?u32 = null,
        comptime bias: u32 = 5,

        pub fn init(_: anytype) @This() {
            @compileError("only DI initializes stream handlers");
        }

        pub fn push(ctx: anytype, x: u32) z.Flow {
            ctx.state.total += ctx.state.apply_scale.call(.{x}) + ctx.state.bias;
            return .more;
        }

        pub fn flush(ctx: anytype) void {
            ctx.state.result.call(.{ctx.state.maybe orelse ctx.state.total});
        }
    };
    const out = &struct {
        var data: u32 = 0;
    }.data;
    const p = z.Stream(H);
    try z.run(z.provide(.{ z.value(out), z.value(Config{ .factor = 2 }) }, p), z.fromSlice(&[_]u32{ 1, 3 }));
    try equal(27, out.*);
    try z.run(z.provide(.{ z.value(out), z.value(Config{ .factor = 8 }) }, p), z.fromSlice(&[_]u32{}));
    try equal(36, out.*);
}

test "handlers after flatten inherit their dependencies" {
    const p = z.pipe(.{ z.flatten(), z.filter(small), z.map(scale), z.forEach(add) });
    const rows = [_][3]u32{ .{ 2, 8, 1 }, .{ 0, 9, 3 } };
    const total = &struct {
        var data: u32 = 0;
    }.data;
    try z.run(z.provide(.{ z.value(total), z.value(Limit{ .max = 3 }), z.value(Config{ .factor = 4 }) }, p), z.fromSlice(&rows));
    try equal(24, total.*);
}

test "binding never treats arbitrary marker names or defaulted user state as DI" {
    const Foreign = struct {
        pub const zrx_di = .bound;
        seed: u32 = 41,
    };
    const H = struct {
        state: Foreign = .{},
        callback: z.Bound(add, 1),

        pub fn push(ctx: anytype, x: u32) z.Flow {
            ctx.state.callback.call(.{ctx.state.state.seed + x});
            return .more;
        }
    };
    const out = &struct {
        var data: u32 = 0;
    }.data;
    try z.run(z.provide(.{ z.value(out), z.value(Foreign{}) }, z.Stream(H)), z.fromSlice(&[_]u32{1}));
    try equal(42, out.*);
}

const Trace = struct {
    buf: [32]u8 = undefined,
    used: usize = 0,
    fail_at: u8 = 0,

    fn event(self: *Trace, key: u8) void {
        self.buf[self.used] = key;
        self.used += 1;
    }

    fn check(self: *const Trace, expected: []const u8) !void {
        try std.testing.expectEqualStrings(expected, self.buf[0..self.used]);
    }

    fn attempt(self: *Trace, key: u8) error{Aborted}!void {
        self.event(key);
        if (self.fail_at == key) return error.Aborted;
    }
};

const DB = struct {
    trace: *Trace,

    fn open(t: *Trace) !DB {
        try t.attempt('A');
        return .{ .trace = t };
    }

    fn close(db: DB) void {
        db.trace.event('a');
    }
};

const Reader = struct {
    trace: *Trace,

    fn open(db: DB) !Reader {
        try db.trace.attempt('B');
        return .{ .trace = db.trace };
    }

    fn close(r: Reader) void {
        r.trace.event('b');
    }
};

const Writer = struct {
    trace: *Trace,

    fn open(db: DB) !Writer {
        try db.trace.attempt('C');
        return .{ .trace = db.trace };
    }

    fn close(w: Writer) void {
        w.trace.event('c');
    }
};

const Session = struct {
    trace: *Trace,

    fn open(reader: Reader, writer: Writer) !Session {
        try reader.trace.attempt('D');
        return .{ .trace = writer.trace };
    }

    fn close(s: Session) void {
        s.trace.event('d');
    }

    fn save(s: Session, x: u64) void {
        s.trace.event('0' + @as(u8, @intCast(x)));
    }
};

fn run(comptime t: *Trace, items: []const u32) !void {
    const p = z.pipe(.{ z.take(1), z.fold(0, accumulate), z.forEach(Session.save) });
    try z.run(z.provide(.{
        z.resource(Session.open, Session.close),
        z.resource(Reader.open, Reader.close),
        z.resource(Writer.open, Writer.close),
        z.resource(DB.open, DB.close),
        z.value(Config{ .factor = 1 }),
        z.value(t),
    }, p), z.fromSlice(items));
}

test "diamond opens once in dependency order and releases after the final flush" {
    const t = &struct {
        var data: Trace = .{};
    }.data;
    try run(t, &.{ 2, 3, 4 });
    try t.check("ABCD3dcba");
    t.* = .{};
    try run(t, &.{});
    try t.check("ABCD0dcba");
}

test "failure at each depth unwinds only successful acquisitions, in reverse" {
    for ("ABCD", [_][]const u8{ "A", "ABa", "ABCba", "ABCDcba" }) |key, expected| {
        const t = &struct {
            var data: Trace = undefined;
        }.data;
        t.* = .{ .fail_at = key };
        try std.testing.expectError(error.Aborted, run(t, &.{3}));
        try t.check(expected);
    }
}

test "a dependency needed only on release is live during cleanup" {
    const H = struct {
        fn open(t: *Trace) Config {
            t.event('B');
            return .{ .factor = 7 };
        }

        fn release(db: DB, c: Config) void {
            db.trace.event('0' + @as(u8, @intCast(c.factor)));
        }
    };
    const t = &struct {
        var data: Trace = .{};
    }.data;
    const out = &struct {
        var data: u32 = 0;
    }.data;
    try z.run(z.provide(.{
        z.resource(H.open, H.release),
        z.resource(DB.open, DB.close),
        z.value(t),
        z.value(out),
    }, z.forEach(add)), z.fromSlice(&[_]u32{1}));
    try equal(1, out.*);
    try t.check("AB7a");
}

test "a source and a sink see the same resource and failure never starts the source" {
    const S = struct {
        pub const Item = u32;
        index: u32 = 4,

        pub fn run(self: *@This(), ctx: anytype) void {
            const db = ctx.get(DB);
            db.trace.event('S');
            self.index += 1;
            _ = ctx.push(self.index);
        }

        fn consume(db: DB, value: u32) void {
            db.trace.event('0' + @as(u8, @intCast(value)));
        }
    };
    const p = z.forEach(S.consume);
    const trace = &struct {
        var data: Trace = .{};
    }.data;
    const deps = .{ z.resource(DB.open, DB.close), z.value(trace) };
    try z.run(z.provide(deps, p), S{});
    try trace.check("AS5a");
    trace.* = .{ .fail_at = 'A' };
    try std.testing.expectError(error.Aborted, z.run(z.provide(deps, p), S{}));
    try trace.check("A");
}

test "a stream's unrelated init declaration is never a DI hook" {
    const H = struct {
        pub fn init(_: u32) @This() {
            return .{};
        }

        pub fn push(_: anytype, _: u32) z.Flow {
            return .more;
        }
    };
    try z.run(z.Stream(H), z.fromSlice(&[_]u32{1}));
}

test "an allocated resource is shared across scopes and released after the final flush" {
    const H = struct {
        const Count = struct { value: u32 = 0 };

        fn open(allocator: std.mem.Allocator) !*Count {
            const count = try allocator.create(Count);
            count.* = .{};
            return count;
        }

        fn close(allocator: std.mem.Allocator, out: *u32, count: *Count) void {
            out.* = count.value;
            allocator.destroy(count);
        }

        fn sum(a: u32, b: u32) u32 {
            return a + b;
        }

        fn observe(count: *Count, x: u32) u32 {
            count.value += 1;
            return x;
        }

        fn record(count: *Count, x: u32) void {
            count.value += x;
        }
    };
    const p = z.pipe(.{
        z.using(.{}, z.map(H.observe)),
        z.provide(.{}, .{ z.fold(2, H.sum), z.forEach(H.record) }),
    });
    const out = &struct {
        var data: u32 = 0;
    }.data;
    try z.run(z.provide(.{
        z.resource(H.open, H.close),
        z.value(std.testing.allocator),
        z.value(out),
    }, p), z.fromSlice(&[_]u32{ 1, 3, 5 }));
    try equal(14, out.*);
}

test "a failed acquisition rolls back through the original borrowed address" {
    const H = struct {
        const Count = struct { n: u8 = 0 };
        var address: *const Count = undefined;
        var released: bool = false;

        fn open() Count {
            return .{};
        }
        fn fail(count: *Count) error{Refused}!u16 {
            address = count;
            count.n = 7;
            return error.Refused;
        }
        fn close(count: *const Count) void {
            released = count == address and count.n == 7;
        }
        fn unexpected(_: u16) void {
            unreachable;
        }
    };
    const app = z.provide(.{
        z.resource(H.fail, H.unexpected),
        z.resource(H.open, H.close),
    }, z.forEach(H.unexpected));
    try std.testing.expectError(error.Refused, z.run(app, z.fromSlice(&[_]u16{1})));
    try std.testing.expect(H.released);
}

test "two streams keep independent addresses through nested use, flush and release" {
    const H = struct {
        const Count = struct { n: u32 = 0 };
        const Observation = struct { count: *const Count };
        var totals: [3]u32 = undefined;
        var closed: usize = 0;

        fn open() Count {
            return .{};
        }
        fn borrow(count: *const Count) Observation {
            return .{ .count = count };
        }
        fn check(count: *Count, reader: Observation) void {
            if (count != reader.count) @panic("resource moved");
        }
        fn record(count: *Count, reader: Observation, item: u32) void {
            check(count, reader);
            count.n += item;
        }
        fn close(count: *Count) void {
            totals[closed] = count.n;
            closed += 1;
        }
        fn sum(acc: u32, item: u32) u32 {
            return acc + item;
        }
    };
    const app = z.provide(.{ z.resource(H.borrow, H.check), z.resource(H.open, H.close) }, .{
        z.fold(1, H.sum),
        z.using(.{}, z.forEach(H.record)),
    });
    var left = app.init(.empty);
    var right = app.init(.empty);
    var a = try left.open();
    var b = try right.open();
    _ = a.push(@as(u32, 2));
    _ = b.push(@as(u32, 8));
    b.close();
    _ = a.push(@as(u32, 3));
    a.close();
    var again = try left.open();
    _ = again.push(@as(u32, 4));
    again.close();
    try equal(3, H.closed);
    try std.testing.expectEqualSlices(u32, &.{ 9, 6, 5 }, &H.totals);
}

test "zero-sized resources still release after a nested pipe" {
    const H = struct {
        var closed = false;
        fn open() @This() {
            return .{};
        }
        fn close(_: *@This()) void {
            closed = true;
        }
        fn consume(_: u32) void {}
    };
    const app = z.pipe(.{z.provide(.{z.resource(H.open, H.close)}, z.forEach(H.consume))});
    var stream = app.init(.empty);
    try equal(0, @sizeOf(@TypeOf(stream)));
    var input = try stream.open();
    try std.testing.expect(!H.closed);
    input.close();
    try std.testing.expect(H.closed);
}
