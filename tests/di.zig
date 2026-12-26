//! Public DI behavior. None of these tests reach into the planner.
const std = @import("std");
const z = @import("zrx");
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
    var out: u64 = 0;
    try z.provide(.{ &out, Limit{ .max = 6 }, Config{ .factor = 3 } }, p).run(source);
    try equal(22, out);
    try z.provide(.{ Config{ .factor = 2 }, &out, Limit{ .max = 6 } }, p).run(source);
    try equal(25, out);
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
    var sum: u32 = 0;
    const p = z.pipe(.{ z.map(H.f), z.forEach(add) });
    try z.provide(.{ Limit{ .max = 5 }, Config{ .factor = 3 }, &sum }, p).run(z.fromSlice(&[_]u32{ 2, 3 }));
    try equal(31, sum);
}

test "custom transform binds several callbacks, keeps state defaults and flushes" {
    const H = struct {
        apply_scale: z.Bound(scale, 1),
        result: z.Bound(add, 1),
        total: u32 = 9,
        maybe: ?u32 = null,
        comptime bias: u32 = 5,

        pub fn apply(self: *@This(), x: u32) void {
            self.total += self.apply_scale.call(.{x}) + self.bias;
        }

        pub fn flush(self: *@This()) void {
            self.result.call(.{self.maybe orelse self.total});
        }
    };
    var out: u32 = 0;
    const p = z.transform(H);
    try z.provide(.{ &out, Config{ .factor = 2 } }, p).run(z.fromSlice(&[_]u32{ 1, 3 }));
    try equal(27, out);
    try z.provide(.{ &out, Config{ .factor = 8 } }, p).run(z.fromSlice(&[_]u32{}));
    try equal(36, out);
}

test "handlers after flatten inherit their dependencies" {
    const p = z.pipe(.{ z.flatten(), z.filter(small), z.map(scale), z.forEach(add) });
    const rows = [_][3]u32{ .{ 2, 8, 1 }, .{ 0, 9, 3 } };
    var total: u32 = 0;
    try z.provide(.{ &total, Limit{ .max = 3 }, Config{ .factor = 4 } }, p).run(z.fromSlice(&rows));
    try equal(24, total);
}

test "binding never treats arbitrary marker names or defaulted user state as DI" {
    const Foreign = struct {
        pub const zrx_di = .bound;
        seed: u32 = 41,
    };
    const H = struct {
        state: Foreign = .{},
        callback: z.Bound(add, 1),

        pub fn apply(self: *@This(), x: u32) void {
            self.callback.call(.{self.state.seed + x});
        }
    };
    var out: u32 = 0;
    try z.provide(.{ &out, Foreign{} }, z.transform(H)).run(z.fromSlice(&[_]u32{1}));
    try equal(42, out);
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

fn run(t: *Trace, items: []const u32) !void {
    const p = z.pipe(.{ z.take(1), z.fold(0, accumulate), z.forEach(Session.save) });
    try z.provide(.{
        z.resource(Session.open, Session.close),
        z.resource(Reader.open, Reader.close),
        z.resource(Writer.open, Writer.close),
        z.resource(DB.open, DB.close),
        Config{ .factor = 1 },
        t,
    }, p).run(z.fromSlice(items));
}

test "diamond opens once in dependency order and releases after the final flush" {
    var t: Trace = .{};
    try run(&t, &.{ 2, 3, 4 });
    try t.check("ABCD3dcba");
    t = .{};
    try run(&t, &.{});
    try t.check("ABCD0dcba");
}

test "failure at each depth unwinds only successful acquisitions, in reverse" {
    for ("ABCD", [_][]const u8{ "A", "ABa", "ABCba", "ABCDcba" }) |key, expected| {
        var t: Trace = .{ .fail_at = key };
        try std.testing.expectError(error.Aborted, run(&t, &.{3}));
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
    var t: Trace = .{};
    var out: u32 = 0;
    try z.provide(.{
        z.resource(H.open, H.release),
        z.resource(DB.open, DB.close),
        &t,
        &out,
    }, z.forEach(add)).run(z.fromSlice(&[_]u32{1}));
    try equal(1, out);
    try t.check("AB7a");
}

test "a source and a sink see the same resource and failure never starts the source" {
    const S = struct {
        pub const Item = u32;
        index: u32 = 4,

        pub fn run(db: DB, self: *@This(), recv: anytype) void {
            db.trace.event('S');
            self.index += 1;
            _ = recv.push(self.index);
        }

        fn consume(db: DB, value: u32) void {
            db.trace.event('0' + @as(u8, @intCast(value)));
        }
    };
    const p = z.forEach(S.consume);
    var trace: Trace = .{};
    const deps = .{ z.resource(DB.open, DB.close), &trace };
    try z.provide(deps, p).run(S{});
    try trace.check("AS5a");
    trace = .{ .fail_at = 'A' };
    try std.testing.expectError(error.Aborted, z.provide(deps, p).run(S{}));
    try trace.check("A");
}

test "a transform's unrelated init declaration is never a DI hook" {
    const H = struct {
        pub fn init(_: u32) @This() {
            return .{};
        }

        pub fn apply(_: *@This(), _: u32) void {}
    };
    try z.provide(.{}, z.transform(H)).run(z.fromSlice(&[_]u32{1}));
}

test "querying the output type of an open pipe needs no bindings" {
    const p = z.pipe(.{ z.map(scale), z.fold(1, accumulate) });
    try std.testing.expect(p.Instance(u32, void, void).Out == u64);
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
    var out: u32 = 0;
    try z.provide(.{
        z.resource(H.open, H.close),
        std.testing.allocator,
        &out,
    }, p).run(z.fromSlice(&[_]u32{ 1, 3, 5 }));
    try equal(14, out);
}

test "a manual root and an open instance borrow the same acquired resource" {
    const H = struct {
        fn read(db: DB, x: u32) u32 {
            db.trace.event('R');
            return x + 1;
        }

        fn write(db: DB, x: u32) void {
            db.trace.event('0' + @as(u8, @intCast(x)));
        }
    };

    var trace: Trace = .{};
    const deps = .{ z.resource(DB.open, DB.close), &trace };
    {
        var di: z.DI(@TypeOf(deps)) = .init(deps);
        try di.acquire();
        defer di.release();

        var root: z.forEach(H.write).Instance(u32, @TypeOf(di), z.End) = .init(&di, .{});
        var stage: z.map(H.read).Instance(u32, @TypeOf(di), @TypeOf(&root)) = .init(&di, &root);
        _ = stage.push(4);
        stage.deinit();
        root.deinit();
        try trace.check("AR5");
    }
    try trace.check("AR5a");
}

test "using computes acquisition and child init errors without binding the parent" {
    const H = struct {
        fn open(_: Config) error{Unavailable}!u32 {
            return 0;
        }
        fn close(_: u32) void {}
        fn start(_: Limit) error{Busy}!u16 {
            return 0;
        }
        fn stop(_: u16) void {}
    };
    const child = z.provide(.{z.resource(H.start, H.stop)}, .{ z.map(scale), z.filter(small) });
    const p = z.using(.{z.resource(H.open, H.close)}, child);
    try std.testing.expect(p.Instance(u32, void, void).Out == error{ Busy, Unavailable }!u32);
}
