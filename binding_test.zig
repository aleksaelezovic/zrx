const std = @import("std");
const di = @import("src/core/di.zig");
const z = @import("stream.zig");

test "one ordered plan acquires a value, then a callback, then a resource using that callback" {
    const H = struct {
        const Callback = di.Bound(times, 1);
        var releases: u32 = 0;
        fn times(factor: u16, n: anytype) u32 {
            return @as(u32, n) * factor;
        }
        fn acquire(callback: Callback) !u32 {
            return callback.call(.{@as(u16, 7)});
        }
        fn release(callback: Callback, result: u32) void {
            releases += callback.call(.{result});
        }
    };
    // Reverse declaration order to exercise dependency sorting.
    const Local = di.Bindings(&.{
        @TypeOf(di.resource(H.acquire, H.release)),
        H.Callback,
        @TypeOf(di.value(@as(u16, 3))),
    });
    const View = struct {
        values: *Local.Storage,
        pub fn get(self: @This(), T: type) T {
            return Local.get(self.values, T);
        }
    };
    var values: Local.Storage = undefined;
    const view = View{ .values = &values };
    try Local.acquire(&values, view);
    try std.testing.expectEqual(21, view.get(u32));
    try std.testing.expectEqual(0, H.releases);
    Local.release(&values, view);
    try std.testing.expectEqual(63, H.releases);
}

test "private Bound fields bind independently and defaults stay ordinary state" {
    const H = struct {
        const Callback = di.Bound(add, 1);
        fn add(bias: u32, n: u32) u32 {
            return bias + n;
        }
        var saved: u32 = 0;
        fn save(x: u32) void {
            saved = x;
        }
    };
    const Double = z.Stream(struct {
        a: H.Callback,
        b: H.Callback,
        count: u32 = 10,
        pub fn push(ctx: anytype, x: u32) z.Flow {
            ctx.state.count += 1;
            return ctx.dest.push(ctx.state.b.call(.{ctx.state.a.call(.{x})}) + ctx.state.count);
        }
    });
    const App = z.provide(.{di.value(@as(u32, 5))}, z.pipe(.{ Double, z.forEach(H.save) }));
    try std.testing.expectEqual(@sizeOf(u32), @sizeOf(@TypeOf(App.init(.empty))));
    var stream_owner = App.init(.empty);
    var stream = try stream_owner.open();
    defer stream.close();
    _ = stream.push(@as(u32, 2));
    try std.testing.expectEqual(23, H.saved);
}

test "an inherited dependency used only during acquire is not retained" {
    const H = struct {
        var seen: u16 = 0;
        fn start(n: u32) u16 {
            return @intCast(n + 3);
        }
        fn stop(n: u16) void {
            seen = n;
        }
        fn save(_: u8) void {}
    };
    const App = z.provide(.{di.value(@as(u32, 9))}, z.provide(.{di.resource(H.start, H.stop)}, z.forEach(H.save)));
    try std.testing.expectEqual(@sizeOf(struct { u32, u16 }), @sizeOf(@TypeOf(App.init(.empty))));
    var stream_owner = App.init(.empty);
    var stream = try stream_owner.open();
    stream.close();
    try std.testing.expectEqual(12, H.seen);
}

test "failure after a callback releases the earlier resource without flushing" {
    const H = struct {
        const C = di.Bound(scale, 1);
        var closed: u8 = 0;
        fn scale(n: u16, x: u16) u16 {
            return n * x;
        }
        fn start() u16 {
            return 5;
        }
        fn stop(n: u16) void {
            closed += @intCast(n);
        }
        fn fail(cb: C) error{Refused}!u32 {
            if (cb.call(.{@as(u16, 2)}) == 10) return error.Refused;
            unreachable;
        }
        fn never(_: u32) void {
            unreachable;
        }
    };
    const Local = di.Bindings(&.{ @TypeOf(di.resource(H.fail, H.never)), H.C, @TypeOf(di.resource(H.start, H.stop)) });
    const View = struct {
        values: *Local.Storage,
        pub fn get(self: @This(), T: type) T {
            return Local.get(self.values, T);
        }
    };
    var values: Local.Storage = undefined;
    try std.testing.expectError(error.Refused, Local.acquire(&values, View{ .values = &values }));
    try std.testing.expectEqual(5, H.closed);
}

test "release observes a replaced pointer in the parent slot" {
    const H = struct {
        var first: u8 = 1;
        var second: u8 = 2;
        var seen: u8 = 0;
        fn make() u32 {
            return 0;
        }
        fn release(p: *u8, _: u32) void {
            seen = p.*;
        }
        fn alter(slot: **u8, _: u8) void {
            slot.* = &second;
        }
    };
    const App = z.provide(.{z.value(&H.first)}, z.provide(.{z.resource(H.make, H.release)}, z.forEach(H.alter)));
    var s_owner = App.init(.empty);
    var s = try s_owner.open();
    _ = s.push(@as(u8, 1));
    s.close();
    try std.testing.expectEqual(2, H.seen);
}
