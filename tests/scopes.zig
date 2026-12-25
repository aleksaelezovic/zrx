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
    const p = z.pipe(.{ z.using(bindings('A'), .{z.fold(@as(u8, 0), add)}), z.forEach(Trace.put) });
    var t: Trace = .{};
    try p.run(src("12"), .{&t});
    try expect("A1!aA2!a", t.log());
}

test "empty input opens only persistent scopes and flushes them" {
    const p = z.pipe(.{
        z.using(bindings('B'), z.map(Session.read)),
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

test "failure in later sequence scope releases previous scopes without flushing" {
    const p = z.pipe(.{
        z.provide(bindings('A'), z.fold(@as(u8, 0), add)),
        z.provide(bindings('B'), z.forEach(Session.write)),
    });
    var t: Trace = .{ .fail_at = 2 };
    try failure(error.Refused, p.run(src("1"), .{&t}));
    try expect("ABb!a", t.log());
}

test "using acquisition failure aborts a pending fold" {
    const p = z.provide(bindings('A'), .{
        z.using(bindings('B'), z.map(pass)), z.fold(@as(u8, 0), add), z.forEach(Session.write),
    });
    var t: Trace = .{ .fail_at = 3 };
    try failure(error.Refused, p.run(src("12"), .{&t}));
    try expect("AB!bBb!a", t.log());
}

test "source failure discards child folds and releases in reverse order" {
    const Source = struct {
        pub const Item = u8;
        pub fn run(_: @This(), out: anytype) !void {
            _ = try out.push('1');
            return error.Broken;
        }
    };
    const p = z.provide(bindings('A'), .{ z.fold(@as(u8, 0), add), z.forEach(Session.write) });
    var t: Trace = .{};
    try failure(error.Broken, p.run(Source{}, .{&t}));
    try expect("A!a", t.log());
}

test "final emission can fail opening a downstream per-item resource" {
    const p = z.pipe(.{
        z.provide(bindings('A'), z.fold(@as(u8, 0), add)),
        z.using(bindings('B'), z.forEach(Session.write)),
    });
    var t: Trace = .{ .fail_at = 2 };
    try failure(error.Refused, p.run(src("1"), .{&t}));
    try expect("ABb!a", t.log());
}

test "a local stop ends the item, a downstream stop ends the stream" {
    const p = z.pipe(.{ z.using(bindings('A'), .{ z.take(1), z.fold(@as(u8, 0), add) }), z.take(2), z.forEach(Trace.put) });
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
    try expect("ABCBACA1!c!b!a", t.log());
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
    try expect("AB2!b!a", t.log());
}

test "a per-item scope may contain a persistent sub-scope" {
    const child = z.provide(bindings('B'), .{ z.fold(@as(u8, 0), add), z.forEach(Session.write) });
    const p = z.using(bindings('A'), child);
    var t: Trace = .{};
    try p.run(src("12"), .{&t});
    try expect("AB1!b!aAB2!b!a", t.log());
}

test "a failed manual push releases resources without flushing a pending fold" {
    const p = z.provide(bindings('A'), .{
        z.using(bindings('B'), z.map(pass)), z.fold(@as(u8, 0), add), z.forEach(Session.write),
    });
    var t: Trace = .{ .fail_at = 3 };
    var scope = try z.di.acquire({}, .{&t});
    defer scope.release();
    var instance: p.Instance(u8, @TypeOf(scope), z.End) = try .init(&scope, .{});
    _ = try instance.push('1');
    try failure(error.Refused, instance.push('2'));
    instance.release();
    try expect("AB!bBb!a", t.log());
}
