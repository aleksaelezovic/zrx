const std = @import("std");
const z = @import("zrx");
const expect = std.testing.expectEqual;
const string = std.testing.expectEqualStrings;

const fixtures = @import("resource_fixture.zig");
const Trace = fixtures.Trace;
const Database = fixtures.Database;
const Service = fixtures.Service;
const App = fixtures.App;

const Sink = struct {
    amount: u32 = 0,
    finishes: usize = 0,
    pub fn push(self: *@This(), x: u32) z.Flow {
        self.amount += x;
        return .more;
    }
    pub fn finish(self: *@This()) void {
        self.finishes += 1;
    }
};
fn multiply(service: Service, item: u32) u32 {
    service.read.db.trace.emit('m');
    return item * service.read.db.amount;
}
fn sum(acc: u32, item: u32) u32 {
    return acc + item;
}
fn record(t: *Trace, _: u32) void {
    t.emit('t');
}
const Total = z.pipe(.{
    z.map(multiply),
    z.fold(0, sum),
    z.tap(record),
});

test "a composite resource supplies independent streams, including empty input" {
    var t: Trace = .{};
    var app: App = .{};
    var sink: Sink = .{};
    {
        const deps = try app.acquire(.{&t});
        defer app.release();
        try string("DWF", t.entries());
        var one = Total.init(deps, &sink);
        var two = Total.init(deps, &sink);
        try string("DWF", t.entries());
        _ = one.push(2);
        _ = one.push(3);
        try expect(0, sink.amount);
        one.finish();
        two.finish();
        try expect(15, sink.amount);
        try expect(0, sink.finishes);
        try string("DWFmmtt", t.entries());
    }
    try string("DWFmmttfwd", t.entries());
}

test "an exact input overrides construction, defaults win inside a constructed value" {
    var t: Trace = .{};
    const db: Database = .{ .trace = &t, .amount = 3 };
    const special: Service = .{ .read = .{ .db = .{ .trace = &t, .amount = 11 } }, .count = 14 };
    const n: u32 = 99;
    const x = z.inject(Service, .{ db, n });
    try expect(0, x.count);
    try expect(3, x.read.db.amount);
    const y = z.inject(Service, .{ db, n, special });
    try expect(14, y.count);
    var out: Sink = .{};
    var p = z.map(multiply).init(.{ db, n, special }, &out);
    _ = p.push(3);
    p.finish();
    try expect(33, out.amount);
}

test "stream flush precedes downstream flush and leaves borrowed destinations alone" {
    const P = z.pipe(.{ z.fold(1, sum), z.fold(2, sum) }).of(u32);
    var sink: Sink = .{};
    var s = P.init(.{@as(u32, 100)}, &sink);
    _ = s.push(10);
    s.finish();
    try expect(13, sink.amount);
    try expect(0, sink.finishes);
}

test "metadata belongs to occurrences on the declaration tree" {
    const op = z.map(multiply);
    const labelled = op.withMeta(.{ .app = .{ .name = "multiply" } });
    const p = z.pipe(.{ labelled, op }).withMeta(.{ .app = .{ .name = "double" } });
    try string("double", p.declaration.zrx_meta.app.name);
    try string("multiply", p.children[0].declaration.zrx_meta.app.name);
    try std.testing.expect(!@hasField(@TypeOf(p.children[1].declaration.zrx_meta), "app"));
    try expect(op.of(u32).Live(*Sink), labelled.of(u32).Live(*Sink));
}

test "custom stream metadata is read without running the stream" {
    const Scale = z.stream(struct {
        pub const zrx_meta = .{ .app = .{ .name = "scale" } };
        pub const Output = u32;
        service: Service,
        pub fn push(self: *@This(), x: u32, dest: anytype) z.Flow {
            return dest.push(x * self.service.read.db.amount);
        }
    });
    try string("scale", Scale.zrx_meta.app.name);
    var t: Trace = .{};
    var out: Sink = .{};
    var s = Scale.init(.{Database{ .trace = &t, .amount = 5 }}, &out);
    _ = s.push(4);
    s.finish();
    try expect(20, out.amount);
}

test "filter receives the same dependency twice and a generic handler gets the item type" {
    const Actions = struct {
        fn keep(a: *Trace, b: *Trace, n: u32) bool {
            if (a != b) @panic("inconsistent injection");
            b.emit('p');
            return n % 2 == 0;
        }
        fn square(n: anytype) @TypeOf(n) {
            return n * n;
        }
    };
    const pair = .{ z.filter(Actions.keep), z.tap(record) };
    const pipeline = z.pipe(.{ z.flatten(), pair, z.map(Actions.square) }).of(*const [3]u32);
    var out: Sink = .{};
    var trace: Trace = .{};
    var live = pipeline.init(.{&trace}, &out);
    try expect(z.Flow.more, live.push(&.{ 2, 3, 4 }));
    live.finish();
    try expect(20, out.amount);
    try string("ptppt", trace.entries());
}

test "a supplied spec cannot replace the stream's local state" {
    const Spec = struct {
        pub const Output = u32;
        delta: u32,
        count: u32 = 0,
        pub fn push(self: *@This(), item: u32, dest: anytype) z.Flow {
            self.count += self.delta;
            return dest.push(self.count + item);
        }
    };
    var out: Sink = .{};
    var live = z.stream(Spec).init(.{ Spec{ .count = 99, .delta = 25 }, @as(u32, 3) }, &out);
    _ = live.push(2);
    live.finish();
    try expect(5, out.amount);
}
