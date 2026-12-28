const z = @import("zrx");
const std = @import("std");
const Batch = z.Batch;
const batch = z.batch;
test "explicit batch type after generic map and partial flush" {
    const H = struct {
        var count: usize = 0;
        var total: u32 = 0;
        fn widen(x: anytype) u16 {
            return @as(u16, x) + 256;
        }
        fn save(b: Batch(u16, 3)) void {
            count += 1;
            for (b.slice()) |x| total += x;
        }
    };
    var o = z.pipe(.{ z.map(H.widen), batch(u16, 3), z.forEach(H.save) }).init(.empty);
    var h = try o.open();
    for ([_]u8{ 1, 2, 3, 4 }) |x| _ = h.push(x);
    h.close();
    try std.testing.expect(H.total == 1034 and H.count == 2);
}
test "root and source share storage, using borrows parent, typed handler accepts both kinds of errors" {
    const H = struct {
        var acquired: usize = 0;
        var released: usize = 0;
        var seen: usize = 0;
        var total: u32 = 0;
        fn acquire(p: *u32) error{Failed}!u16 {
            acquired += 1;
            if (acquired == 2) return error.Failed;
            p.* += 1;
            return @intCast(p.*);
        }
        fn release(_: u16) void {
            released += 1;
        }
        fn calc(v: u16, x: u8) error{Bad}!u16 {
            if (x == 3) return error.Bad;
            return x + v;
        }
        fn sink(val: error{ Failed, Bad }!u16) void {
            seen += 1;
            total += val catch |e| switch (e) {
                error.Failed => 100,
                error.Bad => 200,
            };
        }
        fn run(ctx: anytype) void {
            ctx.get(*u32).* = 10;
            for ([_]u8{ 1, 2, 3 }) |item| _ = ctx.push(item);
        }
    };
    const Each = z.using(.{z.resource(H.acquire, H.release)}, z.map(H.calc));
    const App = z.provide(.{z.value(@as(u32, 0))}, z.pipe(.{ z.pipe(.{Each}), z.forEach(H.sink) }));
    var o = App.init(.empty);
    var h = try o.open();
    defer h.close();
    H.run(&h);
    try std.testing.expect(h.get(u32) == 12);
    try std.testing.expect(H.acquired == 3 and H.released == 2 and H.seen == 3 and H.total == 312);
}
