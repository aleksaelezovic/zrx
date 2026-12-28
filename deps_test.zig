const std = @import("std");
const z = @import("stream.zig");
const di = @import("src/core/di.zig");
const pipe = z.pipe;
const provide = z.provide;
const expect = std.testing.expect;
const eq = std.testing.expectEqual;

test "a provider per occurrence, even when the exact same nested pipeline repeats" {
    const H = struct {
        var seen: [2]*u32 = undefined;
        var n: usize = 0;
        var saved: u32 = 0;
        fn inc(p: *u32, x: anytype) u32 {
            p.* += 1;
            seen[n] = p;
            n += 1;
            return x + p.*;
        }
        fn save(x: u32) void {
            saved = x;
        }
    };
    const P = provide(.{di.value(@as(u32, 10))}, z.map(H.inc));
    const Sub = pipe(.{P});
    const App = pipe(.{ Sub, Sub, z.forEach(H.save) });
    var stream_owner = App.init(.empty);
    var stream = try stream_owner.open();
    defer stream.close();
    try eq(2 * @sizeOf(@TypeOf(P.init(.empty))), @sizeOf(@TypeOf(App.init(.empty))));
    _ = stream.push(@as(u32, 1));
    try eq(23, H.saved);
    try expect(H.seen[0] != H.seen[1]);
    try eq(11, H.seen[0].*);
    try eq(11, H.seen[1].*);
}

test "resource ordering, stable pointers in place, independent streams and reuse" {
    const H = struct {
        const Counter = struct { n: u64 = 0 };
        const Reader = struct { ptr: *Counter };
        var totals: [3]u64 = undefined;
        var released: usize = 0;
        var checked: usize = 0;
        fn counter() Counter {
            return .{};
        }
        fn reader(c: *Counter) Reader {
            return .{ .ptr = c };
        }
        fn check(c: *Counter, r: Reader) void {
            std.debug.assert(c == r.ptr);
            checked += 1;
        }
        fn release(c: *Counter) void {
            std.debug.assert(checked == released + 1);
            totals[released] = c.n;
            released += 1;
        }
        fn record(c: *Counter, r: Reader, x: anytype) void {
            std.debug.assert(c == r.ptr);
            r.ptr.n += x;
        }
    };
    const App = provide(.{
        di.resource(H.reader, H.check),
        di.resource(H.counter, H.release),
    }, z.forEach(H.record));
    var first_owner = App.init(.empty);
    var first = try first_owner.open();
    _ = first.push(@as(u8, 2));
    var second_owner = App.init(.empty);
    var second = try second_owner.open();
    _ = second.push(@as(u8, 7));
    second.close();
    _ = first.push(@as(u8, 3));
    first.close();
    first = try first_owner.open();
    first.close();
    try std.testing.expectEqualSlices(u64, &.{ 7, 5, 0 }, &H.totals);
}

test "shadowing is local and a release-only dependency comes from the parent" {
    const H = struct {
        const Trace = struct { total: u32 = 0 };
        var trace: Trace = .{};
        fn open() u32 {
            return 8;
        }
        fn release(t: *Trace, n: u32) void {
            t.total += n;
        }
        fn plus(n: u32, x: anytype) u32 {
            return x + n;
        }
        fn save(t: *Trace, n: u32, x: u32) void {
            t.total = n * x;
        }
    };
    const App = provide(.{ di.value(&H.trace), di.value(@as(u32, 3)) }, pipe(.{
        provide(.{di.resource(H.open, H.release)}, z.map(H.plus)), z.forEach(H.save),
    }));
    var stream_owner = App.init(.empty);
    var stream = try stream_owner.open();
    _ = stream.push(@as(u8, 1));
    try eq(27, H.trace.total);
    stream.close();
    try eq(35, H.trace.total);
}

test "a 4096-byte dependency is stored once and its updated value reaches release" {
    const H = struct {
        const Big = struct { bytes: [4096]u8 = @splat(0) };
        var result: u8 = 0;
        fn start(big: Big) u8 {
            return big.bytes[0] + 3;
        }
        fn stop(big: Big, x: u8) void {
            result = big.bytes[0] + x;
        }
        fn update(big: *Big, x: u8) void {
            big.bytes[0] = x;
        }
    };
    const App = provide(.{di.value(H.Big{})}, provide(.{di.resource(H.start, H.stop)}, z.forEach(H.update)));
    try expect(@sizeOf(@TypeOf(App.init(.empty))) >= @sizeOf(H.Big));
    try expect(@sizeOf(@TypeOf(App.init(.empty))) <= @sizeOf(H.Big) + 4 * @sizeOf(usize));
    var stream_owner = App.init(.empty);
    var stream = try stream_owner.open();
    _ = stream.push(@as(u8, 10));
    stream.close();
    try eq(13, H.result);
}

test "nested failure releases exactly the opened siblings and ancestors with no flush" {
    const H = struct {
        var log: [32]u8 = undefined;
        var n: usize = 0;
        var fail: bool = true;
        fn put(c: u8) void {
            log[n] = c;
            n += 1;
        }
        fn binding(comptime c: u8) @TypeOf(di.resource(Actions(c).start, Actions(c).stop)) {
            return di.resource(Actions(c).start, Actions(c).stop);
        }
        fn Actions(comptime c: u8) type {
            return struct {
                fn start() error{Refused}!u8 {
                    put(c);
                    if (c == 'C' and fail) return error.Refused;
                    return c;
                }
                fn stop(x: u8) void {
                    put(std.ascii.toLower(x));
                }
            };
        }
        pub fn flush(_: anytype) void {
            put('!');
        }
    };
    const Sink = z.Stream(H);
    const App = provide(.{H.binding('A')}, pipe(.{
        provide(.{H.binding('B')}, provide(.{H.binding('C')}, Sink)),
        pipe(.{provide(.{H.binding('D')}, provide(.{H.binding('E')}, Sink))}),
    }));
    var owner = App.init(.empty);
    try std.testing.expectError(error.Refused, owner.open());
    try std.testing.expectEqualStrings("ADEBCbeda", H.log[0..H.n]);
    H.n = 0;
    H.fail = false;
    var stream = try owner.open();
    stream.close();
    // Both flushes (!) precede every release, including the first sibling's.
    try std.testing.expectEqualStrings("ADEBC!!cbeda", H.log[0..H.n]);
}

test "a partially acquired local group rolls back through the original pointer" {
    const H = struct {
        var original: *u32 = undefined;
        var count: usize = 0;
        fn start() u32 {
            return 1;
        }
        fn fail(n: *u32) error{Refused}!u16 {
            original = n;
            n.* = 9;
            return error.Refused;
        }
        fn stop(n: *u32) void {
            if (n != original or n.* != 9) @panic("stale");
            count += 1;
        }
        fn unexpected(_: u16) void {
            unreachable;
        }
    };
    const App = provide(.{ di.resource(H.fail, H.unexpected), di.resource(H.start, H.stop) }, z.forEach(H.unexpected));
    var owner = App.init(.empty);
    try std.testing.expectError(error.Refused, owner.open());
    try eq(1, H.count);
}

test "zero-byte providers still release for each occurrence" {
    const H = struct {
        var count: usize = 0;
        fn start() @This() {
            return .{};
        }
        fn stop(_: @This()) void {
            count += 1;
        }
        fn keep(x: u8) u8 {
            return x;
        }
    };
    const P = provide(.{di.resource(H.start, H.stop)}, z.map(H.keep));
    const App = pipe(.{ P, P });
    try eq(0, @sizeOf(@TypeOf(App.init(.empty))));
    var stream_owner = App.init(.empty);
    var stream = try stream_owner.open();
    stream.close();
    try eq(2, H.count);
}

test "a borrow remains valid through flush in a downstream sibling" {
    const H = struct {
        var live = false;
        var wasLive = false;
        fn open() u32 {
            live = true;
            return 1;
        }
        fn release(_: u32) void {
            live = false;
        }
        fn borrow(p: *u32, _: u32) *u32 {
            return p;
        }
        pub fn push(ctx: anytype, p: *u32) z.Flow {
            ctx.state.held = p;
            return .more;
        }
        pub fn flush(ctx: anytype) void {
            if (ctx.state.held != null) wasLive = live;
        }
        held: ?*u32 = null,
    };
    const Left = pipe(.{provide(.{di.resource(H.open, H.release)}, z.map(H.borrow))});
    const App = pipe(.{ Left, pipe(.{z.Stream(H)}) });
    var stream_owner = App.init(.empty);
    var stream = try stream_owner.open();
    _ = stream.push(@as(u32, 7));
    stream.close();
    try expect(H.wasLive);
    try expect(!H.live);
}

test "custom stream private state lives in the handle" {
    const Pass = z.Stream(struct {
        n: u64 = 0,
        pub fn push(ctx: anytype, x: u8) z.Flow {
            ctx.state.n += 1;
            return ctx.dest.push(x);
        }
    });
    const H = struct {
        var total: u8 = 0;
        fn inc(n: *u8, x: u8) u8 {
            n.* += 1;
            return n.* + x;
        }
        fn save(x: u8) void {
            total = x;
        }
    };
    const P = provide(.{z.value(@as(u8, 1))}, z.map(H.inc));
    const App = pipe(.{ Pass, P, pipe(.{ Pass, P }), z.forEach(H.save) });
    try eq(2, @sizeOf(@TypeOf(App.init(.empty))));
    var stream_owner = App.init(.empty);
    var stream = try stream_owner.open();
    defer stream.close();
    _ = stream.push(@as(u8, 1));
    try eq(5, H.total);
    _ = stream.push(@as(u8, 1));
    try eq(7, H.total);
}

test "flat groups shadow locally and keep the caller's storage borrowed" {
    var outer: struct { u32, u16 } = .{ 10, 20 };
    var inner: struct { u32 } = .{30};
    const parent = z.Deps.empty.extend(&outer);
    const deps = parent.extend(&inner);
    try eq(2 * @sizeOf(usize), @sizeOf(@TypeOf(deps)));
    try eq(30, deps.get(u32));
    try eq(10, parent.get(u32));
    try expect(deps.get(*u32) == &inner[0]);
    try expect(deps.get(*const u16) == &outer[1]);
    deps.get(*u16).* += 2;
    try eq(22, outer[1]);
}

test "init only attaches deps, open acquires, close sees the caller's current value" {
    const H = struct {
        var opens: usize = 0;
        var releases: usize = 0;
        var last: u32 = 0;
        fn acquire(bias: u32) u16 {
            opens += 1;
            return @intCast(bias + 1);
        }
        fn release(bias: u32, n: u16) void {
            releases += 1;
            last = bias + n;
        }
        fn save(_: u8) void {}
    };
    const App = provide(.{z.resource(H.acquire, H.release)}, z.forEach(H.save));
    var group: struct { u32 } = .{5};
    var stream = App.init(z.Deps.empty.extend(&group));
    try eq(0, H.opens);
    group[0] = 8;
    var handle = try stream.open();
    try eq(1, H.opens);
    try eq(0, H.releases);
    group[0] = 10;
    handle.close();
    try eq(1, H.releases);
    try eq(19, H.last);
}

test "handle binds plain required fields, keeps defaults and can move" {
    const Sink = z.Stream(struct {
        n: *u32,
        bias: u16,
        calls: u16 = 0,
        pub fn push(ctx: anytype, x: u8) z.Flow {
            ctx.state.calls += 1;
            ctx.state.n.* += x + @as(u32, ctx.state.bias) + ctx.state.calls;
            return .more;
        }
    });
    const App = provide(.{z.value(@as(u16, 2))}, Sink);
    var group: struct { u32 } = .{0};
    var stream = App.init(z.Deps.empty.extend(&group));
    var original = try stream.open();
    _ = original.push(@as(u8, 1));
    var moved = original;
    original = undefined;
    _ = moved.push(@as(u8, 2));
    moved.close();
    try eq(10, group[0]);
}

test "failed sibling open releases the downstream resource with the updated parent value" {
    const H = struct {
        var released: usize = 0;
        var last: u32 = 0;
        fn fail(p: *u32) error{Refused}!u8 {
            p.* = 17;
            return error.Refused;
        }
        fn never(_: u8) void {
            unreachable;
        }
        fn start() u16 {
            return 2;
        }
        fn stop(parent: u32, n: u16) void {
            released += 1;
            last = parent + n;
        }
        fn pass(x: u8) u8 {
            return x;
        }
        fn save(_: u8) void {}
    };
    const App = provide(.{z.value(@as(u32, 3))}, pipe(.{
        provide(.{z.resource(H.fail, H.never)}, z.map(H.pass)),
        provide(.{z.resource(H.start, H.stop)}, z.forEach(H.save)),
    }));
    var stream = App.init(.empty);
    try std.testing.expectError(error.Refused, stream.open());
    try eq(1, H.released);
    try eq(19, H.last);
}
