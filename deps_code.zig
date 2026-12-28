//! Compare the real stable storage and provider lifecycle with stack locals.
const std = @import("std");
const z = @import("stream.zig");
const di = @import("src/core/di.zig");
const pipe = z.pipe;
const provide = z.provide;

const H = struct {
    var result: u64 = 0;
    fn add(n: *u32, x: u32) u32 {
        n.* +%= x;
        return n.*;
    }
    fn save(x: u32) void {
        result +%= x;
    }
};

fn repeated(comptime library: bool, xs: []const u32) u64 {
    H.result = 0;
    if (library) {
        const P = provide(.{di.value(@as(u32, 3))}, z.map(H.add));
        const App = pipe(.{ P, pipe(.{ P, z.forEach(H.save) }) });
        var stream_owner = App.init(.empty);
        var stream = stream_owner.open() catch unreachable;
        defer stream.close();
        for (xs) |x| if (stream.push(x) == .done) break;
    } else {
        var a: u32 = 3;
        var b: u32 = 3;
        for (xs) |x| H.save(H.add(&b, H.add(&a, x)));
    }
    return H.result;
}

const Counter = struct {
    n: u64 = 3,
    const Reader = struct { ptr: *Counter };
    fn start() Counter {
        return .{};
    }
    fn stop(c: *Counter) void {
        H.result = c.n;
    }
    fn borrow(c: *Counter) Reader {
        return .{ .ptr = c };
    }
    fn release(r: Reader) void {
        r.ptr.n *%= 7;
    }
    fn addSquare(r: Reader, x: u32) void {
        r.ptr.n +%= @as(u64, x) * x;
    }
    fn add(r: Reader, x: u32) void {
        r.ptr.n +%= x;
    }
};

fn borrowed(comptime library: bool, xs: []const u32) u64 {
    if (library) {
        const App = provide(.{
            di.resource(Counter.borrow, Counter.release),
            di.resource(Counter.start, Counter.stop),
        }, z.forEach(Counter.add));
        var stream_owner = App.init(.empty);
        var stream = stream_owner.open() catch unreachable;
        defer stream.close();
        for (xs) |x| if (stream.push(x) == .done) break;
    } else {
        var c = Counter.start();
        const reader = Counter.borrow(&c);
        for (xs) |x| Counter.add(reader, x);
        Counter.release(reader);
        Counter.stop(&c);
    }
    return H.result;
}

fn nested(comptime library: bool, xs: []const u32) u64 {
    if (library) {
        const Child = provide(.{di.resource(Counter.borrow, Counter.release)}, z.forEach(Counter.addSquare));
        const App = provide(.{di.resource(Counter.start, Counter.stop)}, Child);
        var stream_owner = App.init(.empty);
        var stream = stream_owner.open() catch unreachable;
        defer stream.close();
        for (xs) |x| if (stream.push(x) == .done) break;
    } else {
        var c = Counter.start();
        const reader = Counter.borrow(&c);
        for (xs) |x| Counter.addSquare(reader, x);
        Counter.release(reader);
        Counter.stop(&c);
    }
    return H.result;
}

pub fn Cases(comptime library: bool) type {
    return struct {
        pub fn same_repeat(ptr: [*]const u32, n: usize) callconv(.c) u64 {
            return repeated(library, ptr[0..n]);
        }
        pub fn same_borrow(ptr: [*]const u32, n: usize) callconv(.c) u64 {
            return borrowed(library, ptr[0..n]);
        }
        pub fn same_nested(ptr: [*]const u32, n: usize) callconv(.c) u64 {
            return nested(library, ptr[0..n]);
        }
    };
}

test "provided and handwritten loops produce the same values, including close on empty" {
    var xs: [1025]u32 = undefined;
    for (&xs, 0..) |*x, i| x.* = @as(u32, @intCast(i)) *% 0x9e3779b9;
    inline for (.{ repeated, borrowed, nested }) |run| {
        for ([_]usize{ 0, 1, 2, 3, 7, 15, 100, 257, 1025 }) |n| {
            const hand = run(false, xs[0..n]);
            H.result = 0xdeadbeef;
            try std.testing.expectEqual(hand, run(true, xs[0..n]));
        }
    }
}
