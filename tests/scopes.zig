const std = @import("std");
const internal = @import("zrx_test");
const z = internal.zrx;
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
fn bindings(comptime c: u8) @TypeOf(.{ check, session, z.value(Name{ .c = c }) }) {
    return .{ check, session, z.value(Name{ .c = c }) };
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
        z.provide(.{z.map(Session.read)}, bindings('A')),
        z.map(Session.read),
        z.forEach(Session.write),
    });
    const t = &struct {
        var data: Trace = .{};
    }.data;
    try internal.run(z.provide(p, .{ z.value(t), z.value(Name{ .c = 'P' }), session }), src("12"));
    try expect("PAAP1AP2!ap", t.log());
}

test "using acquires, flushes, releases and resets for each item" {
    const p = z.pipe(.{ z.using(bindings('A'), .{z.fold(@as(u8, 0), add)}), z.forEach(record) });
    const t = &struct {
        var data: Trace = .{};
    }.data;
    try internal.run(z.provide(p, .{z.value(t)}), src("12"));
    try expect("A1!aA2!a", t.log());
}

test "empty input opens only persistent scopes and flushes them" {
    const p = z.pipe(.{
        z.using(bindings('B'), z.map(Session.read)),                                        z.map(recover),
        z.provide(.{ z.fold(@as(u8, 'x'), add), z.forEach(Session.write) }, bindings('A')),
    });
    const t = &struct {
        var data: Trace = .{};
    }.data;
    try internal.run(z.provide(p, .{z.value(t)}), src(""));
    try expect("Ax!a", t.log());
}

test "failed inner initialization rolls back enclosing scopes before input" {
    const p = z.provide(z.provide(z.forEach(Session.write), bindings('B')), bindings('A'));
    const t = &struct {
        var data: Trace = .{ .fail_at = 2 };
    }.data;
    try failure(error.Refused, internal.run(z.provide(p, .{ z.value(t), session, z.value(Name{ .c = 'P' }) }), src("123")));
    try expect("PABb!ap", t.log());
}

test "failed upstream initialization releases the downstream scope without flushing" {
    const p = z.pipe(.{
        z.provide(z.fold(@as(u8, 0), add), bindings('A')),
        z.provide(z.forEach(Session.write), bindings('B')),
    });
    const t = &struct {
        var data: Trace = .{ .fail_at = 2 };
    }.data;
    try failure(error.Refused, internal.run(z.provide(p, .{z.value(t)}), src("1")));
    try expect("BAa!b", t.log());
}

test "using rolls back before sending an error and continues the same fold" {
    const p = z.provide(.{
        z.using(bindings('B'), z.map(pass)), z.map(recover), z.fold(@as(u8, 0), add), z.forEach(Session.write),
    }, bindings('A'));
    const t = &struct {
        var data: Trace = .{ .fail_at = 3 };
    }.data;
    try internal.run(z.provide(p, .{z.value(t)}), src(&.{ 30, 20, 35 }));
    try expect("AB!bBb?B!bA!a", t.log());
}

test "a source pushes errors as items and the handled stream flushes normally" {
    const Source = struct {
        pub const Item = error{Refused}!u8;
        pub fn run(_: @This(), ctx: anytype) void {
            if (ctx.push(30) == .done) return;
            if (ctx.push(error.Refused) == .done) return;
            _ = ctx.push(35);
        }
    };
    const p = z.provide(.{ z.map(recover), z.fold(@as(u8, 0), add), z.forEach(Session.write) }, bindings('A'));
    const t = &struct {
        var data: Trace = .{};
    }.data;
    try internal.run(z.provide(p, .{z.value(t)}), Source{});
    try expect("A?A!a", t.log());
}

test "terminal using emits acquisition errors during final flush" {
    const p = z.pipe(.{
        z.provide(z.fold(@as(u8, 0), add), bindings('A')),
        z.using(bindings('B'), z.forEach(Session.write)),
        z.forEach(report),
    });
    const t = &struct {
        var data: Trace = .{ .fail_at = 2 };
    }.data;
    try internal.run(z.provide(p, .{z.value(t)}), src("1"));
    try expect("ABb?!a", t.log());
}

test "a local stop ends the item, a downstream stop ends the stream" {
    const p = z.pipe(.{ z.using(bindings('A'), .{ z.take(1), z.fold(@as(u8, 0), add) }), z.map(recover), z.take(2), z.forEach(Trace.put) });
    const t = &struct {
        var data: Trace = .{};
    }.data;
    try internal.run(z.provide(p, .{z.value(t)}), src("123"));
    try expect("A1!aA2!a", t.log());
}

test "nested overrides restore parent, siblings can shadow independently" {
    const p = z.provide(.{
        z.provide(z.map(Session.read), bindings('B')),
        z.map(Session.read),
        z.provide(z.map(Session.read), bindings('C')),
        z.map(Session.read),
        z.forEach(Session.write),
    }, bindings('A'));
    const t = &struct {
        var data: Trace = .{};
    }.data;
    try internal.run(z.provide(p, .{z.value(t)}), src("1"));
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
    const p = z.provide(z.forEach(Trace.put), .{z.resource(H.open, H.release)});
    const t = &struct {
        var data: Trace = .{};
    }.data;
    try internal.run(z.provide(p, .{ z.value(t), z.value(Name{ .c = 'P' }) }), src("1"));
    try expect("1L", t.log());
}

test "early stop flushes a provided fold into the next scope once" {
    const p = z.pipe(.{
        z.provide(.{ z.take(2), z.fold(@as(u8, 0), add) }, bindings('A')),
        z.provide(.{ z.fold(@as(u8, 1), add), z.forEach(Session.write) }, bindings('B')),
    });
    const t = &struct {
        var data: Trace = .{};
    }.data;
    try internal.run(z.provide(p, .{z.value(t)}), src(&.{ '0', 1, 1 }));
    try expect("BA2!a!b", t.log());
}

test "a per-item scope may contain a persistent sub-scope" {
    const child = z.provide(.{ z.fold(@as(u8, 0), add), z.forEach(Session.write) }, bindings('B'));
    const p = z.pipe(.{ z.using(bindings('A'), child), z.forEach(report) });
    const t = &struct {
        var data: Trace = .{};
    }.data;
    try internal.run(z.provide(p, .{z.value(t)}), src("12"));
    try expect("AB1!b!aAB2!b!a", t.log());
}

test "a nested provide failure is an item and manual pushing can continue" {
    const child = z.provide(z.map(Session.read), bindings('B'));
    const p = z.pipe(.{ z.using(.{ session, z.value(Name{ .c = 'A' }) }, child), z.forEach(record) });
    const t = &struct {
        var data: Trace = .{ .fail_at = 2 };
    }.data;
    const app = z.provide(p, .{z.value(t)});
    var stream: app.Stream(u8) = .empty;
    var instance = try stream.init();
    for ("123") |x| try std.testing.expectEqual(z.Flow.more, instance.push(x));
    instance.deinit();
    try expect("ABB1!baABba?ABB3!ba", t.log());
}

test "nested initialization failure rolls back each completed tail once" {
    const p = z.pipe(.{
        z.provide(.{
            z.provide(z.map(pass), bindings('B')),
            z.provide(z.fold(@as(u8, 'x'), add), bindings('C')),
        }, bindings('A')),
        z.provide(z.forEach(Session.write), bindings('D')),
    });
    const t = &struct {
        var data: Trace = .{ .fail_at = 4 };
    }.data;
    try failure(error.Refused, internal.run(z.provide(p, .{z.value(t)}), src("")));
    try expect("DACBb!c!a!d", t.log());
}

test "an error from a final push can be handled before the next fold flushes" {
    const p = z.pipe(.{
        z.provide(z.fold(@as(u8, 0), add), bindings('A')),
        z.using(bindings('B'), z.map(pass)),
        z.map(recover),
        z.provide(.{ z.fold(@as(u8, 'x'), add), z.forEach(Session.write) }, bindings('C')),
    });
    const t = &struct {
        var data: Trace = .{ .fail_at = 3 };
    }.data;
    try internal.run(z.provide(p, .{z.value(t)}), src("1"));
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
    const t = &struct {
        var data: Trace = .{ .fail_at = 1 };
    }.data;
    const p = z.using(bindings('A'), z.map(pass));
    var scope: internal.Root(z.provide(p, .{z.value(t)})) = .{};
    try scope.acquire({});
    defer scope.release({});
    var recv: Downstream = .{};
    var instance: internal.Instance(p, u8, @TypeOf(scope), *Downstream) = .init(&scope, &recv);
    try std.testing.expectEqual(z.Flow.done, instance.push('1'));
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
    const t = &struct {
        var data: Trace = .{ .fail_at = 2 };
    }.data;
    try internal.run(z.provide(p, .{z.value(t)}), src("012"));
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
    const stage = z.provide(z.map(H.read), .{z.resource(H.open, H.close)});
    const pair = z.pipe(.{ stage, stage });
    const p = z.pipe(.{ pair, .{pair}, z.forEach(Trace.put) });
    const t = &struct {
        var data: Trace = .{};
    }.data;
    {
        const supplied = z.provide(p, .{z.value(t)});
        var scope: internal.Root(supplied) = .{};
        try scope.acquire({});
        defer scope.release({});
        try expect("ABCD", t.log());
        const Instance = internal.Instance(supplied, u8, @TypeOf(scope), internal.End);
        var instance: Instance = .init(&scope, .{});
        try expect("ABCD", t.log());
        _ = instance.push('1');
        instance.deinit();
        try expect("ABCDDCBA1", t.log());
    }
    try expect("ABCDDCBA1dcba", t.log());
}

test "using prepares nested provides per item and leaves the persistent parent open" {
    const each = z.using(.{}, z.provide(z.map(Session.read), bindings('B')));
    const p = z.provide(.{ each, z.map(recover), z.map(Session.read), z.forEach(Session.write) }, bindings('A'));
    const t = &struct {
        var data: Trace = .{ .fail_at = 3 };
    }.data;
    try internal.run(z.provide(p, .{z.value(t)}), src("12"));
    try expect("ABBA1!bBb?A\x00!a", t.log());
}

test "source sees runtime root bindings while a provided sink sees its own bindings" {
    const Source = struct {
        pub const Item = u8;
        pub fn run(_: @This(), ctx: anytype) void {
            const n = ctx.get(Name);
            _ = ctx.push(n.c);
        }
        fn save(t: *Trace, n: Name, item: u8) void {
            t.put(item);
            t.put(n.c);
        }
    };
    const p = z.provide(z.forEach(Source.save), .{z.value(Name{ .c = 'C' })});
    const t = &struct {
        var data: Trace = .{};
    }.data;
    const Input = struct {
        var name: Name = undefined;
        fn read() Name {
            return name;
        }
        fn close(_: Name) void {}
    };
    const app = z.provide(p, .{ z.value(t), z.resource(Input.read, Input.close) });
    for ("AB") |c| {
        Input.name = .{ .c = c };
        try internal.run(app, Source{});
    }
    try expect("ACBC", t.log());
}

test "nested provides add no storage to the live instance" {
    const sink = z.forEach(Session.write);
    const p = z.pipe(.{z.provide(z.provide(sink, bindings('B')), bindings('A'))});
    const t = &struct {
        var data: Trace = .{};
    }.data;
    {
        var scope: internal.Root(z.provide(p, .{z.value(t)})) = .{};
        try scope.acquire({});
        defer scope.release({});
        var instance: internal.Instance(p, u8, @TypeOf(scope), internal.End) = .init(&scope, .{});
        defer instance.deinit();
        try std.testing.expectEqual(@sizeOf(internal.Instance(z.pipe(.{sink}), u8, void, internal.End)), @sizeOf(@TypeOf(instance)));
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
    const p = z.pipe(.{z.provide(z.forEach(Sink.save), .{z.value(Name{ .c = 3 })})});
    var scope: internal.Root(p) = .{};
    try scope.acquire({});
    defer scope.release({});
    var instance: internal.Instance(p, u8, @TypeOf(scope), internal.End) = .init(&scope, .{});
    defer instance.deinit();
    _ = instance.push(2);
    try std.testing.expectEqual(5, Sink.saved);
}

test "runtime Io and allocator pass through provide and using to the source and handler" {
    const Source = struct {
        const Self = @This();
        pub const Item = u8;
        pub fn run(_: Self, ctx: anytype) void {
            const io = ctx.get(std.Io);
            if (io.userdata != std.testing.io.userdata or io.vtable != std.testing.io.vtable) return;
            _ = ctx.push('X');
        }
        fn save(t: *Trace, io: std.Io, allocator: std.mem.Allocator, item: u8) void {
            if (io.userdata != std.testing.io.userdata or io.vtable != std.testing.io.vtable) return;
            const x = allocator.create(u8) catch return;
            defer allocator.destroy(x);
            x.* = item;
            t.put(x.*);
        }
        fn getIo() std.Io {
            return std.testing.io;
        }
        fn open() std.heap.ArenaAllocator {
            return .init(std.testing.allocator);
        }
        fn allocatorFor(arena: *std.heap.ArenaAllocator) std.mem.Allocator {
            return arena.allocator();
        }
        fn noop(_: anytype) void {}
    };
    const t = &struct {
        var data: Trace = .{};
    }.data;
    const p = z.provide(z.using(.{}, z.forEach(Source.save)), .{});
    const app = z.provide(p, .{
        z.value(t),                                   z.resource(Source.getIo, Source.noop),
        z.resource(Source.allocatorFor, Source.noop), z.resource(Source.open, std.heap.ArenaAllocator.deinit),
    });
    try internal.run(app, Source{});
    try expect("X", t.log());
}

test "inherited values are stored only once in the scope tree" {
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
    const stage = z.provide(z.map(H.read), .{z.resource(H.open, H.close)});
    const p = z.pipe(.{ stage, stage, z.forEach(Trace.put) });
    const t = &struct {
        var data: Trace = .{};
    }.data;
    const data: Large = .{ .bytes = .{ 1, 2 } ++ @as([4094]u8, @splat(0)) };
    const supplied = z.provide(p, .{ z.value(data), z.value(t) });
    {
        var scope: internal.Root(supplied) = .{};
        try scope.acquire({});
        defer scope.release({});
        try std.testing.expect(@sizeOf(@TypeOf(scope)) < @sizeOf(Large) + 64);
        const Instance = internal.Instance(supplied, u8, @TypeOf(scope), internal.End);
        var instance: Instance = .init(&scope, .{});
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
    var receiver: internal.Instance(tail, u8, void, @TypeOf(&recv)) = .init(&internal.empty, &recv);
    const p = z.pipe(.{
        z.fold(@as(u8, 1), add),
        z.provide(.{z.provide(.{z.fold(@as(u8, 2), add)}, .{})}, .{}),
        z.fold(@as(u8, 4), add),
    });
    var scope: internal.Root(p) = .{};
    try scope.acquire({});
    defer scope.release({});
    var instance: internal.Instance(p, u8, @TypeOf(scope), @TypeOf(&receiver)) = .init(&scope, &receiver);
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
        z.provide(.{ z.map(pass), z.fold(@as(u8, 1), add) }, .{}),
        z.fold(@as(u8, 2), add),
        z.forEach(Trace.put),
    });
    const t = &struct {
        var data: Trace = .{};
    }.data;
    var scope: internal.Root(z.provide(p, .{z.value(t)})) = .{};
    try scope.acquire({});
    defer scope.release({});

    var original: internal.Instance(p, u8, @TypeOf(scope), internal.End) = .init(&scope, .{});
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
        z.provide(.{ z.map(pass), z.fold(@as(u8, 1), add) }, .{}),
    });
    var scope: internal.Root(p) = .{};
    try scope.acquire({});
    defer scope.release({});

    var original: internal.Instance(p, u8, @TypeOf(scope), Receiver) = .init(&scope, .{});
    _ = original.push(10);
    var moved = original;
    try std.testing.expect(moved.recv() != original.recv());
    moved.recv().total = 2;
    moved.deinit();
    try std.testing.expectEqual(13, moved.recv().total);
    try std.testing.expectEqual(0, original.recv().total);
}

test "runtime bindings compose through repeated stages and a per-item child" {
    const H = struct {
        fn mark(t: *Trace, name: Name, x: u8) u8 {
            t.put(name.c);
            return x;
        }

        var a: Name = undefined;
        var b: Name = undefined;
        fn readA() Name {
            return a;
        }
        fn readB() Name {
            return b;
        }
        fn close(_: Name) void {}
    };
    const t = &struct {
        var data: Trace = .{};
    }.data;
    H.a = .{ .c = 'A' };
    H.b = .{ .c = 'B' };
    const mark_pipe = z.map(H.mark);
    const first = z.provide(mark_pipe, .{z.resource(H.readA, H.close)});
    const second = z.provide(mark_pipe, .{z.resource(H.readB, H.close)});
    const group = z.pipe(.{ first, .{second} });
    try std.testing.expect(@TypeOf(group) == z.Operator);
    const each = z.using(.{z.resource(H.readB, H.close)}, .{ mark_pipe, first, mark_pipe });
    const p = z.provide(.{ group, each, z.forEach(Trace.put) }, .{z.value(t)});
    try internal.run(p, src("1"));
    var stream: p.Stream(u8) = .empty;
    var input = try stream.init();
    defer input.deinit();
    try std.testing.expectEqual(.more, input.push('2'));
    try expect("ABBAB1ABBAB2", t.log());
}

test "error-only output widens through bound and custom handlers" {
    const H = struct {
        fn open() error{Busy}!u16 {
            return error.Busy;
        }
        fn close(_: u16) void {}
        fn sink(_: u8) void {
            @panic("a failed acquisition must skip the child");
        }
        fn collect(t: *Trace, value: anyerror!u8) void {
            t.put(value catch '!');
        }
        fn recoverBusy(value: anyerror!u8) u8 {
            return value catch '?';
        }
        fn reduce(acc: anytype, value: anyerror!u8) @TypeOf(acc) {
            return acc + (value catch 1);
        }
        pub fn apply(_: *@This(), value: anyerror!u8) z.Emit(u8) {
            return .{ .one = value catch 'X' };
        }
    };
    const p = z.using(.{z.resource(H.open, H.close)}, z.forEach(H.sink));
    try std.testing.expect(internal.Instance(p, u8, void, void).Out == error{Busy});
    const t = &struct {
        var data: Trace = .{};
    }.data;
    try internal.run(z.provide(.{ p, z.forEach(H.collect) }, .{z.value(t)}), src("1"));
    try internal.run(z.provide(.{ p, z.map(H.recoverBusy), z.forEach(Trace.put) }, .{z.value(t)}), src("1"));
    try internal.run(z.provide(.{ p, z.fold(@as(u8, '0'), H.reduce), z.forEach(Trace.put) }, .{z.value(t)}), src("12"));
    try internal.run(z.provide(.{ p, z.transform(H), z.forEach(Trace.put) }, .{z.value(t)}), src("1"));
    try expect("!?2X", t.log());
}

test "a manual using distinguishes a local last from a stop during flush" {
    const Receiver = struct {
        calls: u8 = 0,
        pub fn push(self: *@This(), x: u8) z.Flow {
            self.calls += 1;
            return if (x == 2) .done else .more;
        }
    };
    const p = z.using(.{}, .{ z.take(1), z.fold(@as(u8, 0), add) });
    var out: Receiver = .{};
    var stage: internal.Instance(p, u8, void, @TypeOf(&out)) = .init(&internal.empty, &out);
    defer stage.deinit();
    try std.testing.expectEqual(.more, stage.push(1));
    try std.testing.expectEqual(.done, stage.push(2));
    try std.testing.expectEqual(2, out.calls);
}

test "a provided sequence can precede another stage at each nesting depth" {
    const H = struct {
        fn bump(x: u8) u8 {
            return x + 1;
        }
        fn Nested(comptime depth: usize) type {
            return struct {
                const pipe = if (depth == 0) z.map(bump) else z.provide(.{
                    Nested(depth - 1).pipe, z.map(bump),
                }, .{});
            };
        }
    };
    const t = &struct {
        var data: Trace = .{};
    }.data;
    const p = z.pipe(.{ H.Nested(16).pipe, z.forEach(Trace.put) });
    try internal.run(z.provide(p, .{z.value(t)}), src("0"));
    try expect("A", t.log());
}
