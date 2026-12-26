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
    try z.provide(.{ &t, Name{ .c = 'P' }, session }, p).run(src("12"));
    try expect("PAAP1AP2!ap", t.log());
}

test "using acquires, flushes, releases and resets for each item" {
    const p = z.pipe(.{ z.using(bindings('A'), .{z.fold(@as(u8, 0), add)}), z.forEach(record) });
    var t: Trace = .{};
    try z.provide(.{&t}, p).run(src("12"));
    try expect("A1!aA2!a", t.log());
}

test "empty input opens only persistent scopes and flushes them" {
    const p = z.pipe(.{
        z.using(bindings('B'), z.map(Session.read)),                                        z.map(recover),
        z.provide(bindings('A'), .{ z.fold(@as(u8, 'x'), add), z.forEach(Session.write) }),
    });
    var t: Trace = .{};
    try z.provide(.{&t}, p).run(src(""));
    try expect("Ax!a", t.log());
}

test "failed inner initialization rolls back enclosing scopes before input" {
    const p = z.provide(bindings('A'), z.provide(bindings('B'), z.forEach(Session.write)));
    var t: Trace = .{ .fail_at = 2 };
    try failure(error.Refused, z.provide(.{ &t, session, Name{ .c = 'P' } }, p).run(src("123")));
    try expect("PABb!ap", t.log());
}

test "failed upstream initialization releases the downstream scope without flushing" {
    const p = z.pipe(.{
        z.provide(bindings('A'), z.fold(@as(u8, 0), add)),
        z.provide(bindings('B'), z.forEach(Session.write)),
    });
    var t: Trace = .{ .fail_at = 2 };
    try failure(error.Refused, z.provide(.{&t}, p).run(src("1")));
    try expect("BAa!b", t.log());
}

test "using rolls back before sending an error and continues the same fold" {
    const p = z.provide(bindings('A'), .{
        z.using(bindings('B'), z.map(pass)), z.map(recover), z.fold(@as(u8, 0), add), z.forEach(Session.write),
    });
    var t: Trace = .{ .fail_at = 3 };
    try z.provide(.{&t}, p).run(src(&.{ 30, 20, 35 }));
    try expect("AB!bBb?B!bA!a", t.log());
}

test "a source pushes errors as items and the handled stream flushes normally" {
    const Source = struct {
        pub const Item = error{Refused}!u8;
        pub fn run(_: @This(), recv: anytype) void {
            if (recv.push(30) == .done) return;
            if (recv.push(error.Refused) == .done) return;
            _ = recv.push(35);
        }
    };
    const p = z.provide(bindings('A'), .{ z.map(recover), z.fold(@as(u8, 0), add), z.forEach(Session.write) });
    var t: Trace = .{};
    try z.provide(.{&t}, p).run(Source{});
    try expect("A?A!a", t.log());
}

test "terminal using emits acquisition errors during final flush" {
    const p = z.pipe(.{
        z.provide(bindings('A'), z.fold(@as(u8, 0), add)),
        z.using(bindings('B'), z.forEach(Session.write)),
        z.forEach(report),
    });
    var t: Trace = .{ .fail_at = 2 };
    try z.provide(.{&t}, p).run(src("1"));
    try expect("ABb?!a", t.log());
}

test "a local stop ends the item, a downstream stop ends the stream" {
    const p = z.pipe(.{ z.using(bindings('A'), .{ z.take(1), z.fold(@as(u8, 0), add) }), z.map(recover), z.take(2), z.forEach(Trace.put) });
    var t: Trace = .{};
    try z.provide(.{&t}, p).run(src("123"));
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
    try z.provide(.{&t}, p).run(src("1"));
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
    try z.provide(.{ &t, Name{ .c = 'P' } }, p).run(src("1"));
    try expect("1L", t.log());
}

test "early stop flushes a provided fold into the next scope once" {
    const p = z.pipe(.{
        z.provide(bindings('A'), .{ z.take(2), z.fold(@as(u8, 0), add) }),
        z.provide(bindings('B'), .{ z.fold(@as(u8, 1), add), z.forEach(Session.write) }),
    });
    var t: Trace = .{};
    try z.provide(.{&t}, p).run(src(&.{ '0', 1, 1 }));
    try expect("BA2!a!b", t.log());
}

test "a per-item scope may contain a persistent sub-scope" {
    const child = z.provide(bindings('B'), .{ z.fold(@as(u8, 0), add), z.forEach(Session.write) });
    const p = z.pipe(.{ z.using(bindings('A'), child), z.forEach(report) });
    var t: Trace = .{};
    try z.provide(.{&t}, p).run(src("12"));
    try expect("AB1!b!aAB2!b!a", t.log());
}

test "a nested provide failure is an item and manual pushing can continue" {
    const child = z.provide(bindings('B'), z.map(Session.read));
    const p = z.pipe(.{ z.using(.{ session, Name{ .c = 'A' } }, child), z.forEach(record) });
    var t: Trace = .{ .fail_at = 2 };
    var scope = try z.di.acquire(z.provide(.{&t}, p));
    defer scope.release();
    var instance = p.init(u8, &scope, z.End{});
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
    try failure(error.Refused, z.provide(.{&t}, p).run(src("")));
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
    try z.provide(.{&t}, p).run(src("1"));
    try expect("CABb?x!a!c", t.log());
}

test "an external receiver can stop on an error item and stays caller-owned" {
    const Downstream = struct {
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
    const p = z.using(bindings('A'), z.map(pass));
    var scope = try z.di.acquire(z.provide(.{&t}, p));
    defer scope.release();
    var recv: Downstream = .{};
    var instance: p.Instance(u8, @TypeOf(scope), *Downstream) = .init(&scope, &recv);
    try std.testing.expectEqual(z.Flow.done, instance.push('1'));
    try std.testing.expectEqual(z.Flow.done, instance.push('2'));
    instance.deinit();
    try std.testing.expectEqual(1, recv.calls);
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
    try z.provide(.{&t}, p).run(src("012"));
    try expect("Ax!aAa?A2!a", t.log());
}

test "manual acquisition prepares distinct scopes for repeated nested pipes before init" {
    const H = struct {
        fn open(t: *Trace) Name {
            t.attempts += 1;
            const c = @as(u8, @intCast(t.attempts)) + 'A' - 1;
            t.put(c);
            return .{ .c = c };
        }
        fn close(t: *Trace, name: Name) void {
            t.put(std.ascii.toLower(name.c));
        }
        fn read(t: *Trace, name: Name, x: u8) u8 {
            t.put(name.c);
            return x;
        }
    };
    const stage = z.provide(.{z.resource(H.open, H.close)}, z.map(H.read));
    const pair = z.pipe(.{ stage, stage });
    const p = z.pipe(.{ pair, .{pair}, z.forEach(Trace.put) });
    var t: Trace = .{};
    {
        const program = z.provide(.{&t}, p);
        var scope = try z.di.acquire(program);
        defer scope.release();
        try expect("ABCD", t.log());
        var instance = p.init(u8, &scope, z.End{});
        try expect("ABCD", t.log());
        _ = instance.push('1');
        instance.deinit();
        try expect("ABCDDCBA1", t.log());
    }
    try expect("ABCDDCBA1dcba", t.log());
}

test "using prepares nested provides per item and leaves the persistent parent open" {
    const each = z.using(.{}, z.provide(bindings('B'), z.map(Session.read)));
    const p = z.provide(bindings('A'), .{ each, z.map(recover), z.map(Session.read), z.forEach(Session.write) });
    var t: Trace = .{ .fail_at = 3 };
    try z.provide(.{&t}, p).run(src("12"));
    try expect("ABBA1!bBb?A\x00!a", t.log());
}

test "source sees runtime root bindings while a provided sink sees its own bindings" {
    const Source = struct {
        pub const Item = u8;
        pub fn run(n: Name, _: @This(), recv: anytype) void {
            _ = recv.push(n.c);
        }
        fn save(t: *Trace, n: Name, item: u8) void {
            t.put(item);
            t.put(n.c);
        }
    };
    const p = z.provide(.{Name{ .c = 'C' }}, z.forEach(Source.save));
    var t: Trace = .{};
    for ("AB") |c| try z.provide(.{ &t, Name{ .c = c } }, p).run(Source{});
    try expect("ACBC", t.log());
}

test "manual init removes nested provides from the runtime stage" {
    const sink = z.forEach(Session.write);
    const p = z.pipe(.{z.provide(bindings('A'), z.provide(bindings('B'), sink))});
    var t: Trace = .{};
    {
        var scope = try z.di.acquire(z.provide(.{&t}, p));
        defer scope.release();
        var instance = p.init(u8, &scope, z.End{});
        defer instance.deinit();
        try std.testing.expectEqual(@sizeOf(z.pipe(.{sink}).Instance(u8, void, z.End)), @sizeOf(@TypeOf(instance)));
        _ = instance.push('1');
    }
    try expect("AB1!b!a", t.log());
}

test "a pipe with no root arguments can be acquired directly" {
    const Sink = struct {
        var saved: u8 = 0;
        fn save(n: Name, item: u8) void {
            saved = n.c + item;
        }
    };
    const p = z.pipe(.{z.provide(.{Name{ .c = 3 }}, z.forEach(Sink.save))});
    var scope = try z.di.acquire(p);
    defer scope.release();
    var instance = p.init(u8, &scope, z.End{});
    defer instance.deinit();
    _ = instance.push(2);
    try std.testing.expectEqual(5, Sink.saved);
}

test "runtime Io and allocator pass through provide and using to the source and handler" {
    const Source = struct {
        const Self = @This();
        pub const Item = u8;
        pub fn run(io: std.Io, _: Self, recv: anytype) void {
            if (io.userdata != std.testing.io.userdata or io.vtable != std.testing.io.vtable) return;
            _ = recv.push('X');
        }
        fn save(t: *Trace, io: std.Io, allocator: std.mem.Allocator, item: u8) void {
            if (io.userdata != std.testing.io.userdata or io.vtable != std.testing.io.vtable) return;
            const x = allocator.create(u8) catch return;
            defer allocator.destroy(x);
            x.* = item;
            t.put(x.*);
        }
        fn execute(io: std.Io, allocator: std.mem.Allocator, t: *Trace) !void {
            const p = z.provide(.{}, z.using(.{}, z.forEach(save)));
            const program = z.provide(.{ io, allocator, t }, p);
            try program.run(Self{});
        }
    };
    var t: Trace = .{};
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try Source.execute(std.testing.io, arena.allocator(), &t);
    try expect("X", t.log());
}

test "inherited values are stored only once in a movable tree" {
    const Large = struct { bytes: [4096]u8 };
    const H = struct {
        fn open(data: Large) Name {
            return .{ .c = data.bytes[0] };
        }
        fn close(data: Large, t: *Trace, n: Name) void {
            t.put(n.c);
            t.put(data.bytes[1]);
        }
        fn read(data: Large, n: Name, x: u8) u8 {
            return x + n.c + data.bytes[1];
        }
    };
    const stage = z.provide(.{z.resource(H.open, H.close)}, z.map(H.read));
    const p = z.pipe(.{ stage, stage, z.forEach(Trace.put) });
    var t: Trace = .{};
    var data: Large = .{ .bytes = @splat(0) };
    data.bytes[0] = 1;
    data.bytes[1] = 2;
    const program = z.provide(.{ data, &t }, p);
    {
        var original = try z.di.acquire(program);
        var scope = original;
        original = undefined;
        defer scope.release();
        try std.testing.expect(@sizeOf(@TypeOf(scope)) < @sizeOf(Large) + 64);
        var instance = p.init(u8, &scope, z.End{});
        defer instance.deinit();
        _ = instance.push(1);
    }
    try expect("\x07\x01\x02\x01\x02", t.log());
}

test "nested sequences flush in order and leave the caller's sequence open" {
    const Downstream = struct {
        calls: usize = 0,
        value: u8 = 0,

        pub fn push(self: *@This(), item: u8) z.Flow {
            self.calls += 1;
            self.value = item;
            return .more;
        }
    };

    var recv: Downstream = .{};
    const tail = z.pipe(.{z.fold(@as(u8, 8), add)});
    var receiver = tail.init(u8, &z.empty_di, &recv);
    const p = z.pipe(.{
        z.fold(@as(u8, 1), add),
        z.provide(.{}, .{z.provide(.{}, .{z.fold(@as(u8, 2), add)})}),
        z.fold(@as(u8, 4), add),
    });
    var scope = try z.di.acquire(p);
    defer scope.release();
    var instance = p.init(u8, &scope, &receiver);
    _ = instance.push(16);
    instance.deinit();
    try std.testing.expectEqual(0, recv.calls);
    receiver.deinit();
    try std.testing.expectEqual(1, recv.calls);
    try std.testing.expectEqual(31, recv.value);
}

test "moving an initialized sequence preserves nested forwarding and teardown" {
    const p = z.pipe(.{
        z.map(pass),
        z.provide(.{}, .{ z.map(pass), z.fold(@as(u8, 1), add) }),
        z.fold(@as(u8, 2), add),
        z.forEach(Trace.put),
    });
    var t: Trace = .{};
    var scope = try z.di.acquire(z.provide(.{&t}, p));
    defer scope.release();

    var original = p.init(u8, &scope, z.End{});
    _ = original.push(10);
    var moved = original;
    original = undefined;
    _ = moved.push(20);
    moved.deinit();
    try expect("!", t.log());
}

test "recv follows a by-value receiver after moving a nested pipe" {
    const Receiver = struct {
        total: u8 = 0,

        pub fn push(self: *@This(), item: u8) z.Flow {
            self.total += item;
            return .more;
        }
    };
    const p = z.pipe(.{
        z.map(pass),
        z.provide(.{}, .{ z.map(pass), z.fold(@as(u8, 1), add) }),
    });
    var scope = try z.di.acquire(p);
    defer scope.release();

    var original = p.init(u8, &scope, Receiver{});
    _ = original.push(10);
    var moved = original;
    try std.testing.expect(moved.recv() != original.recv());
    moved.recv().total = 2;
    moved.deinit();
    try std.testing.expectEqual(13, moved.recv().total);
    try std.testing.expectEqual(0, original.recv().total);
}
