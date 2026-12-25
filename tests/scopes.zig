const std = @import("std");
const z = @import("zrx");
const expect = std.testing.expectEqualStrings;
const failure = std.testing.expectError;

const Trace = struct {
    data: [128]u8 = undefined,
    n: usize = 0,
    attempts: usize = 0,
    fail_at: usize = 0,
    fn put(self: *Trace, x: u8) void {
        self.data[self.n] = x;
        self.n += 1;
    }
    fn log(self: *Trace) []const u8 {
        return self.data[0..self.n];
    }
};
const Name = struct { c: u8 };
const Session = struct {
    trace: *Trace,
    name: Name,
    fn open(t: *Trace, name: Name) Session {
        t.put(name.c);
        return .{ .trace = t, .name = name };
    }
    fn close(s: Session) void {
        s.trace.put(std.ascii.toLower(s.name.c));
    }
    fn read(s: Session, x: u8) u8 {
        s.trace.put(s.name.c);
        return x;
    }
    fn write(s: Session, x: u8) void {
        s.trace.put(x);
    }
};
const Check = struct {
    fn open(s: Session) !Check {
        s.trace.attempts += 1;
        if (s.trace.attempts == s.trace.fail_at) return error.Refused;
        return .{};
    }
    fn close(s: Session, _: Check) void {
        s.trace.put('!');
    }
};
const session = z.resource(Session.open, Session.close);
const check = z.resource(Check.open, Check.close);
fn bindings(comptime c: u8) @TypeOf(.{ check, session, Name{ .c = c } }) {
    return .{ check, session, Name{ .c = c } };
}
fn add(x: u8, y: u8) u8 {
    return x + y;
}
fn recover(t: *Trace, item: error{Refused}!u8) u8 {
    return item catch {
        t.put('?');
        return 0;
    };
}
fn record(t: *Trace, item: error{Refused}!u8) void {
    t.put(item catch '?');
}
fn report(t: *Trace, err: error{Refused}) void {
    switch (err) {
        error.Refused => t.put('?'),
    }
}
fn pass(x: u8) u8 {
    return x;
}
fn src(xs: []const u8) @TypeOf(z.fromSlice(xs)) {
    return z.fromSlice(xs);
}

test "provide shadows inherited values and resources only within its child" {
    const p = z.pipe(.{
        z.provide(bindings('A'), .{z.map(Session.read)}),
        z.map(Session.read),
        z.forEach(Session.write),
    });
    var t: Trace = .{};
    try p.run(src("12"), .{ &t, Name{ .c = 'P' }, session });
    try expect("PAAP1AP2!ap", t.log());
}

test "using acquires, flushes, releases and resets for each item" {
    const p = z.pipe(.{ z.using(bindings('A'), .{z.fold(@as(u8, 0), add)}), z.forEach(record) });
    var t: Trace = .{};
    try p.run(src("12"), .{&t});
    try expect("A1!aA2!a", t.log());
}

test "empty input opens only persistent scopes and flushes them" {
    const p = z.pipe(.{
        z.using(bindings('B'), z.map(Session.read)),                                        z.map(recover),
        z.provide(bindings('A'), .{ z.fold(@as(u8, 'x'), add), z.forEach(Session.write) }),
    });
    var t: Trace = .{};
    try p.run(src(""), .{&t});
    try expect("Ax!a", t.log());
}

test "failed inner initialization rolls back enclosing scopes before input" {
    const p = z.provide(bindings('A'), z.provide(bindings('B'), z.forEach(Session.write)));
    var t: Trace = .{ .fail_at = 2 };
    try failure(error.Refused, p.run(src("123"), .{ &t, session, Name{ .c = 'P' } }));
    try expect("PABb!ap", t.log());
}

test "failed upstream initialization releases the downstream scope without flushing" {
    const p = z.pipe(.{
        z.provide(bindings('A'), z.fold(@as(u8, 0), add)),
        z.provide(bindings('B'), z.forEach(Session.write)),
    });
    var t: Trace = .{ .fail_at = 2 };
    try failure(error.Refused, p.run(src("1"), .{&t}));
    try expect("BAa!b", t.log());
}

test "using rolls back before sending an error and continues the same fold" {
    const p = z.provide(bindings('A'), .{
        z.using(bindings('B'), z.map(pass)), z.map(recover), z.fold(@as(u8, 0), add), z.forEach(Session.write),
    });
    var t: Trace = .{ .fail_at = 3 };
    try p.run(src(&.{ 30, 20, 35 }), .{&t});
    try expect("AB!bBb?B!bA!a", t.log());
}

test "source failure discards child folds and releases in reverse order" {
    const Source = struct {
        pub const Item = u8;
        pub fn run(_: @This(), out: anytype) !void {
            _ = out.push('1');
            return error.Broken;
        }
    };
    const p = z.provide(bindings('A'), .{ z.fold(@as(u8, 0), add), z.forEach(Session.write) });
    var t: Trace = .{};
    try failure(error.Broken, p.run(Source{}, .{&t}));
    try expect("A!a", t.log());
}

test "terminal using emits acquisition errors during final flush" {
    const p = z.pipe(.{
        z.provide(bindings('A'), z.fold(@as(u8, 0), add)),
        z.using(bindings('B'), z.forEach(Session.write)),
        z.forEach(report),
    });
    var t: Trace = .{ .fail_at = 2 };
    try p.run(src("1"), .{&t});
    try expect("ABb?!a", t.log());
}

test "a local stop ends the item, a downstream stop ends the stream" {
    const p = z.pipe(.{ z.using(bindings('A'), .{ z.take(1), z.fold(@as(u8, 0), add) }), z.map(recover), z.take(2), z.forEach(Trace.put) });
    var t: Trace = .{};
    try p.run(src("123"), .{&t});
    try expect("A1!aA2!a", t.log());
}

test "nested overrides restore parent, siblings can shadow independently" {
    const p = z.provide(bindings('A'), .{
        z.provide(bindings('B'), z.map(Session.read)),
        z.map(Session.read),
        z.provide(bindings('C'), z.map(Session.read)),
        z.map(Session.read),
        z.forEach(Session.write),
    });
    var t: Trace = .{};
    try p.run(src("1"), .{&t});
    try expect("ACBBACA1!b!c!a", t.log());
}

test "a release-only dependency can come from a parent" {
    const H = struct {
        fn open() Name {
            return .{ .c = 'L' };
        }
        fn release(t: *Trace, n: Name) void {
            t.put(n.c);
        }
    };
    const p = z.provide(.{z.resource(H.open, H.release)}, z.forEach(Trace.put));
    var t: Trace = .{};
    try p.run(src("1"), .{ &t, Name{ .c = 'P' } });
    try expect("1L", t.log());
}

test "early stop flushes a provided fold into the next scope once" {
    const p = z.pipe(.{
        z.provide(bindings('A'), .{ z.take(2), z.fold(@as(u8, 0), add) }),
        z.provide(bindings('B'), .{ z.fold(@as(u8, 1), add), z.forEach(Session.write) }),
    });
    var t: Trace = .{};
    try p.run(src(&.{ '0', 1, 1 }), .{&t});
    try expect("BA2!a!b", t.log());
}

test "a per-item scope may contain a persistent sub-scope" {
    const child = z.provide(bindings('B'), .{ z.fold(@as(u8, 0), add), z.forEach(Session.write) });
    const p = z.pipe(.{ z.using(bindings('A'), child), z.forEach(report) });
    var t: Trace = .{};
    try p.run(src("12"), .{&t});
    try expect("AB1!b!aAB2!b!a", t.log());
}

test "a nested provide failure is an item and manual pushing can continue" {
    const child = z.provide(bindings('B'), z.map(Session.read));
    const p = z.pipe(.{ z.using(.{ session, Name{ .c = 'A' } }, child), z.forEach(record) });
    var t: Trace = .{ .fail_at = 2 };
    var scope = try z.di.acquire({}, .{&t});
    defer scope.release();
    var instance: p.Instance(u8, @TypeOf(scope), z.End) = try .init(&scope, .{});
    for ("123") |x| try std.testing.expectEqual(z.Flow.more, instance.push(x));
    instance.deinit();
    try expect("ABB1!baABba?ABB3!ba", t.log());
}

test "nested initialization failure rolls back each completed tail once" {
    const p = z.pipe(.{
        z.provide(bindings('A'), .{
            z.provide(bindings('B'), z.map(pass)),
            z.provide(bindings('C'), z.fold(@as(u8, 'x'), add)),
        }),
        z.provide(bindings('D'), z.forEach(Session.write)),
    });
    var t: Trace = .{ .fail_at = 4 };
    try failure(error.Refused, p.run(src(""), .{&t}));
    try expect("DACBb!c!a!d", t.log());
}

test "an error from a final push can be handled before the next fold flushes" {
    const p = z.pipe(.{
        z.provide(bindings('A'), z.fold(@as(u8, 0), add)),
        z.using(bindings('B'), z.map(pass)),
        z.map(recover),
        z.provide(bindings('C'), .{ z.fold(@as(u8, 'x'), add), z.forEach(Session.write) }),
    });
    var t: Trace = .{ .fail_at = 3 };
    try p.run(src("1"), .{&t});
    try expect("CABb?x!a!c", t.log());
}

test "an external receiver can stop on an error item and stays caller-owned" {
    const Out = struct {
        calls: usize = 0,
        pub fn push(self: *@This(), item: error{Refused}!u8) z.Flow {
            self.calls += 1;
            _ = item catch return .done;
            return .more;
        }
        pub fn deinit(_: *@This()) void {
            @panic("only the caller can finalize this receiver");
        }
    };
    var t: Trace = .{ .fail_at = 1 };
    var scope = try z.di.acquire({}, .{&t});
    defer scope.release();
    var out: Out = .{};
    const p = z.using(bindings('A'), z.map(pass));
    var instance: p.Instance(u8, @TypeOf(scope), *Out) = try .init(&scope, &out);
    try std.testing.expectEqual(z.Flow.done, instance.push('1'));
    try std.testing.expectEqual(z.Flow.done, instance.push('2'));
    instance.deinit();
    try std.testing.expectEqual(1, out.calls);
    try expect("Aa", t.log());
}

test "using merges acquisition and handler errors into one error union" {
    const H = struct {
        fn parse(x: u8) error{Invalid}!u8 {
            if (x == '0') return error.Invalid;
            return x;
        }
        fn save(t: *Trace, item: error{ Invalid, Refused }!u8) void {
            t.put(item catch |err| switch (err) {
                error.Refused => '?',
                error.Invalid => 'x',
            });
        }
    };
    const p = z.pipe(.{ z.using(bindings('A'), z.map(H.parse)), z.forEach(H.save) });
    var t: Trace = .{ .fail_at = 2 };
    try p.run(src("012"), .{&t});
    try expect("Ax!aAa?A2!a", t.log());
}
