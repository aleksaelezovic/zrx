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
    try string("double", p.meta.app.name);
    try string("multiply", p.children[0].meta.app.name);
    try std.testing.expect(!@hasField(@TypeOf(p.children[1].meta), "app"));
    var sink: Sink = .{};
    var trace: Trace = .{};
    const deps = .{Database{ .trace = &trace, .amount = 5 }};
    try expect(@TypeOf(op.init(deps, &sink)), @TypeOf(labelled.init(deps, &sink)));
}

test "custom stream metadata is read without running the stream" {
    const Scale = z.stream(struct {
        pub const meta = .{ .app = .{ .name = "scale" } };
        pub const Output = u32;
        service: Service,
        pub fn push(self: *@This(), x: u32, dest: anytype) z.Flow {
            return dest.push(x * self.service.read.db.amount);
        }
    });
    try string("scale", Scale.meta.app.name);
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

test "only a sequence has children and each occurrence has fresh state" {
    const Counter = struct {
        pub const Output = u32;
        n: u32 = 0,
        pub fn push(self: *@This(), item: u32, dest: anytype) z.Flow {
            self.n += item;
            return dest.push(self.n);
        }
    };
    const ordinary = z.stream(Counter);
    const p = z.pipe(.{ ordinary, z.pipe(.{ordinary}) });
    try std.testing.expect(!@hasDecl(ordinary, "children"));
    try std.testing.expect(!@hasDecl(ordinary, "specs"));
    try std.testing.expect(!@hasDecl(z.flatten(), "children"));
    try expect(2, p.children.len);
    try expect(1, p.children[1].children.len);
    var sink: Sink = .{};
    var live = p.init(.{Counter{ .n = 100 }}, &sink);
    _ = live.push(1); // 1 -> 1
    _ = live.push(2); // 3 -> 4
    live.finish();
    try expect(5, sink.amount);
}

test "finishing nested folds stops at a caller-supplied live fold" {
    var sink: Sink = .{};
    var tail = z.fold(100, sum).init(.{}, &sink);
    const first = z.pipe(.{z.fold(1, sum)});
    const p = z.pipe(.{ first, z.fold(2, sum) });
    var left = p.init(.{}, &tail);
    var right = p.init(.{}, &tail);
    _ = left.push(7);
    left.finish();
    right.finish(); // empty, still emits its two seeds
    try expect(0, sink.amount);
    tail.finish();
    try expect(113, sink.amount);
    try expect(0, sink.finishes);
}

test "known inputs resolve at construction, generic sequences retain their original children" {
    const Math = struct {
        fn widen(n: u8) u32 {
            return n;
        }
        fn identity(n: anytype) @TypeOf(n) {
            return n;
        }
    };
    const generic = z.map(Math.identity);
    const tail = z.pipe(.{generic}).withMeta(.{ .label = "tail" });
    try expect(null, tail.Input);
    try expect(generic, tail.children[0]);
    const head = z.map(Math.widen);
    const p = z.pipe(.{ head, tail });
    try expect(u8, p.Input);
    try expect(u32, p.Output);
    try expect(p, p.of(u8));
    try string("tail", p.children[1].meta.label);
    inline for (.{ head, generic, tail, p }) |S| try std.testing.expect(!@hasDecl(S, "Live"));
    var sink: Sink = .{};
    var instance = p.init(.{}, &sink);
    _ = instance.push(5);
    instance.finish();
    try expect(5, sink.amount);
}

test "a destination passed by value is a copy and is never finished by the stage" {
    const original: Sink = .{};
    var instance = z.fold(1, sum).init(.{}, original);
    _ = instance.push(2);
    instance.finish();
    try expect(0, original.amount);
    try expect(3, instance.dest.amount);
    try expect(0, instance.dest.finishes);
}
