const std = @import("std");
const z = @import("zrx_test").zrx;
const map = z.map;
const tap = z.tap;
const forEach = z.forEach;
const pipe = z.pipe;
const expectEqual = std.testing.expectEqual;

test "generic nested pipes preserve u16 until a wider sink" {
    const H = struct {
        var trace: [4]u32 = undefined;
        var n: usize = 0;
        fn widen(x: anytype) @Int(.unsigned, 2 * @bitSizeOf(@TypeOf(x))) {
            return @as(u16, x) + 256;
        }
        fn log(x: anytype) void {
            comptime std.debug.assert(@TypeOf(x) == u16);
            trace[n] = x;
            n += 1;
        }
        fn twice(x: anytype) @TypeOf(x) {
            comptime std.debug.assert(@TypeOf(x) == u16);
            return x * 2;
        }
        fn save(x: u32) void {
            trace[n] = x;
            n += 1;
        }
    };
    const App = pipe(.{
        pipe(.{ map(H.widen), tap(H.log) }),
        pipe(.{ pipe(.{map(H.twice)}), forEach(H.save) }),
    });
    var stream_owner = App.init(.empty);
    var stream = try stream_owner.open();
    defer stream.close();
    try expectEqual(0, @sizeOf(@TypeOf(App.init(.empty))));
    try expectEqual(z.Flow.more, stream.push(@as(u8, 1)));
    try expectEqual(z.Flow.more, stream.push(@as(u8, 2)));
    try std.testing.expectEqualSlices(u32, &.{ 257, 514, 258, 516 }, &H.trace);
}

test "one binding per distinct dependency, generic pushes and independent instances" {
    const H = struct {
        factor: u16,
        calls: *usize,
        var total: u64 = 0;
        pub fn get(self: @This(), T: type) T {
            self.calls.* += 1;
            return self.factor;
        }
        fn scale(a: u16, b: u16, x: anytype) @TypeOf(x) {
            return x * (a + b);
        }
        fn save(x: anytype) void {
            total += x;
        }
    };
    const App = pipe(.{ pipe(.{map(H.scale)}), forEach(H.save) });
    var n: usize = 0;
    var a_owner = App.init(H{ .factor = 2, .calls = &n });
    var a = try a_owner.open();
    defer a.close();
    var b_owner = App.init(H{ .factor = 5, .calls = &n });
    var b = try b_owner.open();
    defer b.close();
    try expectEqual(2, n);
    try expectEqual(@sizeOf(u16), @sizeOf(@TypeOf(a.input)));
    _ = a.push(@as(u32, 2));
    _ = b.push(@as(u64, 3));
    _ = a.push(@as(u64, 4));
    try expectEqual(54, H.total);
    try expectEqual(2, n);
}

test "nested pipe propagates done and only borrows its destination" {
    const H = struct {
        result: u32 = 0,
        fn inc(x: anytype) @TypeOf(x) {
            return x + 1;
        }
        pub fn push(self: *@This(), x: u32) z.Flow {
            self.result += x;
            return .done;
        }
        pub fn close(_: *@This()) void {
            @panic("closed borrowed destination");
        }
    };
    const App = pipe(.{ map(H.inc), pipe(.{map(H.inc)}) });
    var stream_owner = App.init(.empty);
    var stream = try stream_owner.open();
    var a: H = .{};
    var b: H = .{};
    try expectEqual(z.Flow.done, stream.input.push(.{ .owner = &stream_owner.app, .deps = stream_owner.deps, .dest = &a }, @as(u32, 5)));
    try expectEqual(z.Flow.done, stream.input.push(.{ .owner = &stream_owner.app, .deps = stream_owner.deps, .dest = &b }, @as(u32, 7)));
    stream.close();
    try expectEqual(7, a.result);
    try expectEqual(9, b.result);
}

test "flush follows nested pipes in order and can emit through the remaining children" {
    const H = struct {
        var observed: u16 = 0;
        fn twice(x: anytype) @TypeOf(x) {
            return x * 2;
        }
        fn save(x: anytype) void {
            observed = x;
        }
        pub fn flush(ctx: anytype) void {
            _ = ctx.dest.push(@as(u16, 21));
        }
    };
    const App = pipe(.{ pipe(.{z.Stream(H)}), pipe(.{ map(H.twice), forEach(H.save) }) });
    var stream_owner = App.init(.empty);
    var stream = try stream_owner.open();
    stream.close();
    try expectEqual(42, H.observed);
}

test {
    _ = @import("stream_code.zig");
}

test "a custom Pipe composes with Stream and closes after flush" {
    const Pass = z.Pipe(struct {
        const Self = @This();
        count: u32,

        pub fn open(self: *Self, deps: anytype) !Handle {
            self.count = deps.get(u32);
            return .{ .count = &self.count };
        }

        pub fn close(self: *Self, deps: anytype) void {
            deps.get(*u32).* = self.count;
        }

        pub const Handle = struct {
            count: *u32,

            pub fn push(self: *@This(), ctx: anytype, item: u32) z.Flow {
                self.count.* += item;
                return ctx.dest.push(self.count.*);
            }

            pub fn flush(self: *@This(), ctx: anytype) void {
                self.count.* += 1;
                _ = ctx.dest.push(self.count.*);
            }
        };
    });
    const H = struct {
        var total: u32 = 0;
        fn save(x: u32) void {
            total += x;
        }
    };
    const App = pipe(.{ Pass, forEach(H.save) });
    var group: struct { u32 } = .{2};
    var owner = App.init(z.Deps.empty.extend(&group));
    var handle = try owner.open();
    _ = handle.push(@as(u32, 3));
    try expectEqual(5, H.total);
    try expectEqual(2, group[0]);
    handle.close();
    try expectEqual(11, H.total);
    try expectEqual(6, group[0]);
}
