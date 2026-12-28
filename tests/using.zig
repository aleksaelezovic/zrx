const z = @import("zrx_test").zrx;
const std = @import("std");
test "using child stop is local and downstream stop reached from flush escapes" {
    const H = struct {
        var closed: u32 = 0;
        var total: u32 = 0;
        fn make() u16 {
            return 10;
        }
        fn release(_: u16) void {
            closed += 1;
        }
        const Last = struct {
            value: u16,
            pub fn push(ctx: anytype, x: u8) z.Flow {
                ctx.state.value += x;
                return .done;
            }
            pub fn flush(ctx: anytype) void {
                _ = ctx.dest.push(ctx.state.value);
            }
        };
        const Stop = struct {
            pub fn push(_: anytype, x: u16) z.Flow {
                total += x;
                return if (total > 20) .done else .more;
            }
        };
    };
    const Each = z.using(.{z.resource(H.make, H.release)}, z.Stream(H.Last));
    var owner = z.pipe(.{ Each, z.Stream(H.Stop) }).init(.empty);
    var h = try owner.open();
    defer h.close();
    try std.testing.expect(h.push(@as(u8, 1)) == .more);
    try std.testing.expect(h.push(@as(u8, 2)) == .done);
    try std.testing.expect(H.total == 23 and H.closed == 2);
}
test "root view, nested shadowing, nested acquisition failure, terminal using" {
    const H = struct {
        var runs: u32 = 0;
        var released: u32 = 0;
        var failure: u32 = 0;
        var result: u32 = 0;
        fn acquire(x: u32) u16 {
            return @intCast(x);
        }
        fn release(_: u16) void {
            released += 1;
        }
        fn start(x: u16) error{Fail}!u8 {
            runs += 1;
            if (runs == 1) return error.Fail;
            return @intCast(x);
        }
        fn stop(_: u8) void {}
        fn sink(x: u8, item: u8) void {
            result = x + item;
        }
        fn report(_: error{Fail}) void {
            failure += 1;
        }
    };
    const leaf = z.provide(.{z.resource(H.start, H.stop)}, z.forEach(H.sink));
    const Each = z.using(.{z.resource(H.acquire, H.release)}, leaf);
    const Inner = z.provide(.{z.value(@as(u32, 20))}, Each);
    const App = z.provide(.{z.value(@as(u32, 10))}, z.pipe(.{ Inner, z.forEach(H.report) }));
    var owner = App.init(.empty);
    var h = try owner.open();
    defer h.close();
    try std.testing.expect(h.get(u32) == 10);
    _ = h.push(@as(u8, 1));
    try std.testing.expect(H.released == 1 and H.failure == 1);
    _ = h.push(@as(u8, 2));
    try std.testing.expect(H.result == 22 and H.released == 2 and H.failure == 1);
}

test "a downstream stop during push survives the child's final flush" {
    const Child = z.Stream(struct {
        pub fn push(ctx: anytype, x: u8) z.Flow {
            return ctx.dest.push(x);
        }

        pub fn flush(ctx: anytype) void {
            _ = ctx.dest.push(@as(u8, 0));
        }
    });
    const Sink = struct {
        var calls: usize = 0;
        pub fn push(_: anytype, _: u8) z.Flow {
            calls += 1;
            return .done;
        }
    };
    try z.run(z.pipe(.{ z.using(.{}, Child), z.Stream(Sink) }), z.fromSlice("ab"));
    try std.testing.expectEqual(1, Sink.calls);
}
