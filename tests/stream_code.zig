//! The same workload runs as a loop, a flat pipe and a nested pipe.
//! The tap and sink both affect the returned value.
const std = @import("std");
const z = @import("zrx_test").zrx;
const map = z.map;
const tap = z.tap;
const forEach = z.forEach;
const pipe = z.pipe;

pub const Mode = enum { hand, flat, nested };

const Totals = struct {
    sum: u64 = 0,
    bits: u16 = 0,
    fn result(self: @This()) u64 {
        return self.sum ^ (@as(u64, self.bits) << 48);
    }
};

fn widen(x: anytype) @Int(.unsigned, 2 * @bitSizeOf(@TypeOf(x))) {
    return @as(u16, x) * 3 + 256;
}
fn square(x: anytype) @TypeOf(x) {
    return x *% x;
}
fn aggregate(comptime mode: Mode, items: []const u8) u64 {
    const H = struct {
        var totals: Totals = .{};
        fn log(x: anytype) void {
            totals.bits ^= x;
        }
        fn save(x: anytype) void {
            totals.sum +%= x;
        }
    };
    H.totals = .{};
    if (mode == .hand) {
        for (items) |item| {
            const x = widen(item);
            H.log(x);
            H.save(square(x));
        }
    } else {
        const App = if (mode == .flat)
            pipe(.{ map(widen), tap(H.log), map(square), forEach(H.save) })
        else
            pipe(.{ pipe(.{ map(widen), tap(H.log) }), pipe(.{ pipe(.{map(square)}), forEach(H.save) }) });
        var stream_owner = App.init(.empty);
        var stream = stream_owner.open() catch unreachable;
        defer stream.close();
        for (items) |item| if (stream.push(item) == .done) break;
    }
    return H.totals.result();
}

fn bound(comptime mode: Mode, items: []const u8, bias: u16) u64 {
    const Deps = struct {
        totals: *Totals,
        bias: u16,
        pub fn get(self: @This(), T: type) T {
            return if (T == u16) self.bias else self.totals;
        }
        fn add(b: u16, x: anytype) u16 {
            return b +% x;
        }
        fn log(t: *Totals, x: anytype) void {
            t.bits ^= x;
        }
        fn save(t: *Totals, x: anytype) void {
            t.sum +%= x;
        }
    };
    var totals: Totals = .{};
    if (mode == .hand) {
        for (items) |item| {
            const x = Deps.add(bias, item);
            Deps.log(&totals, x);
            Deps.save(&totals, x);
        }
    } else {
        const App = if (mode == .flat)
            pipe(.{ map(Deps.add), tap(Deps.log), forEach(Deps.save) })
        else
            pipe(.{ map(Deps.add), pipe(.{ tap(Deps.log), forEach(Deps.save) }) });
        var stream_owner = App.init(Deps{ .totals = &totals, .bias = bias });
        var stream = stream_owner.open() catch unreachable;
        defer stream.close();
        for (items) |item| if (stream.push(item) == .done) break;
    }
    return totals.result();
}

fn stop(comptime mode: Mode, items: []const u8, limit: u16) u64 {
    const Dest = struct {
        total: u64 = 0,
        limit: u16,
        pub fn push(self: *@This(), x: u16) z.Flow {
            self.total +%= x;
            return if (x >= self.limit) .done else .more;
        }
    };
    var dest: Dest = .{ .limit = limit };
    if (mode == .hand) {
        for (items) |x| if (dest.push(square(widen(x))) == .done) break;
    } else {
        const App = if (mode == .flat) pipe(.{ map(widen), map(square) }) else pipe(.{ pipe(.{map(widen)}), pipe(.{map(square)}) });
        var stream_owner = App.init(.empty);
        var stream = stream_owner.open() catch unreachable;
        defer stream.close();
        for (items) |item| if (stream.input.push(.{ .owner = &stream_owner.app, .deps = stream_owner.deps, .dest = &dest }, item) == .done) break;
    }
    return dest.total;
}

pub fn Cases(comptime mode: Mode) type {
    return struct {
        pub fn same_generic(ptr: [*]const u8, n: usize) callconv(.c) u64 {
            return aggregate(mode, ptr[0..n]);
        }
        pub fn same_bound(ptr: [*]const u8, n: usize, bias: u16) callconv(.c) u64 {
            return bound(mode, ptr[0..n], bias);
        }
        pub fn same_stop(ptr: [*]const u8, n: usize, limit: u16) callconv(.c) u64 {
            return stop(mode, ptr[0..n], limit);
        }
    };
}

test "all three optimized fixtures agree on empty, short and long input" {
    var data: [1025]u8 = undefined;
    for (&data, 0..) |*x, i| x.* = @truncate(i * 79 + 13);
    inline for (.{ Mode.flat, Mode.nested }) |mode| {
        const Hand = Cases(.hand);
        const App = Cases(mode);
        for ([_]usize{ 0, 1, 2, 3, 17, 63, 64, 257, 1025 }) |n| {
            try std.testing.expectEqual(Hand.same_generic(&data, n), App.same_generic(&data, n));
            for ([_]u16{ 0, 10, 256, 32768, 65535 }) |arg| {
                try std.testing.expectEqual(Hand.same_bound(&data, n, arg), App.same_bound(&data, n, arg));
                try std.testing.expectEqual(Hand.same_stop(&data, n, arg), App.same_stop(&data, n, arg));
            }
        }
    }
}
