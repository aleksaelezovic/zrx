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
    const Self = @This();
    amount: u32 = 0,
    finishes: usize = 0,
    pub fn push(self: *Self, x: u32) z.Flow {
        self.amount += x;
        return .more;
    }
    pub fn finish(self: *Self) void {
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
        var one = Total.of(u32).init(deps, &sink);
        var two = Total.of(u32).init(deps, &sink);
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
    var p = z.map(multiply).of(u32).init(.{ db, n, special }, &out);
    _ = p.push(3);
    p.finish();
    try expect(33, out.amount);
}

test "upstream finish precedes downstream finish and leaves borrowed destinations alone" {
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
    try string("multiply", p.params.children[0].meta.app.name);
    try std.testing.expect(!@hasField(@TypeOf(p.params.children[1].meta), "app"));
    var sink: Sink = .{};
    var trace: Trace = .{};
    const deps = .{Database{ .trace = &trace, .amount = 5 }};
    try expect(@TypeOf(op.of(u32).init(deps, &sink)), @TypeOf(labelled.of(u32).init(deps, &sink)));
}

test "custom stream metadata is read without running the stream" {
    const Scale = z.stream(struct {
        const Self = @This();
        pub const meta = .{ .app = .{ .name = "scale" } };
        pub const Output = u32;
        service: Service,
        pub fn push(self: *Self, x: u32, dest: anytype) z.Flow {
            return dest.push(x * self.service.read.db.amount);
        }
    });
    try string("scale", Scale.meta.app.name);
    var t: Trace = .{};
    var out: Sink = .{};
    var s = Scale.of(u32).init(.{Database{ .trace = &t, .amount = 5 }}, &out);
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

test "an exact spec supplies the initial state including its dependencies" {
    const Spec = struct {
        const Self = @This();
        pub const Output = u32;
        delta: u32,
        count: u32 = 0,
        pub fn push(self: *Self, item: u32, dest: anytype) z.Flow {
            self.count += self.delta;
            return dest.push(self.count + item);
        }
    };
    var out: Sink = .{};
    var live = z.stream(Spec).of(u32).init(.{ Spec{ .count = 99, .delta = 25 }, @as(u32, 3) }, &out);
    _ = live.push(2);
    live.finish();
    try expect(126, out.amount);
}

test "only a sequence has children and each occurrence copies its initial state" {
    const Counter = struct {
        const Self = @This();
        pub const Output = u32;
        n: u32 = 0,
        pub fn push(self: *Self, item: u32, dest: anytype) z.Flow {
            self.n += item;
            return dest.push(self.n);
        }
    };
    const ordinary = z.stream(Counter);
    const p = z.pipe(.{ ordinary, z.pipe(.{ordinary}) });
    try std.testing.expect(!@hasDecl(ordinary, "children"));
    try std.testing.expect(!@hasDecl(ordinary, "specs"));
    try std.testing.expect(!@hasDecl(z.flatten(), "children"));
    try expect(2, p.params.children.len);
    try expect(1, p.params.children[1].params.children.len);
    var sink: Sink = .{};
    var live = p.of(u32).init(.{Counter{ .n = 100 }}, &sink);
    _ = live.push(1); // 101 -> 201
    _ = live.push(2); // 103 -> 304
    live.finish();
    try expect(505, sink.amount);
}

test "finishing nested folds stops at a caller-supplied live fold" {
    var sink: Sink = .{};
    var tail = z.fold(100, sum).of(u32).init(.{}, &sink);
    const first = z.pipe(.{z.fold(1, sum)});
    const p = z.pipe(.{ first, z.fold(2, sum) });
    var left = p.of(u32).init(.{}, &tail);
    var right = p.of(u32).init(.{}, &tail);
    _ = left.push(7);
    left.finish();
    right.finish(); // empty, still emits its two seeds
    try expect(0, sink.amount);
    tail.finish();
    try expect(113, sink.amount);
    try expect(0, sink.finishes);
}

test "inputs resolve on demand, generic sequences retain their original children" {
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
    try std.testing.expect(!@hasDecl(tail, "Input"));
    try expect(generic, tail.params.children[0]);
    const head = z.map(Math.widen);
    const p = z.pipe(.{ head, tail });
    try expect(u8, p.of(u8).Input);
    try expect(u32, p.of(u8).Output);
    try std.testing.expect(!@hasDecl(p, "Input"));
    try string("tail", p.params.children[1].meta.label);
    inline for (.{ head, generic, tail, p }) |S| try std.testing.expect(!@hasDecl(S, "Live"));
    var sink: Sink = .{};
    var instance = p.of(u8).init(.{}, &sink);
    _ = instance.push(5);
    instance.finish();
    try expect(5, sink.amount);
}

test "a destination passed by value is a copy and is never finished by the stage" {
    const original: Sink = .{};
    var instance = z.fold(1, sum).of(u32).init(.{}, original);
    _ = instance.push(2);
    instance.finish();
    try expect(0, original.amount);
    try expect(3, instance.dest.amount);
    try expect(0, instance.dest.finishes);
}

test "a generic declaration defers its factory and keeps labels out of the instance" {
    const Offset = struct {
        fn make(In: type, comptime amount: u8) type {
            return struct {
                const Self = @This();
                pub const Input = In;
                pub const Output = In;
                pub const meta = .{ .label = "factory" };
                pub fn push(_: *Self, item: In, dest: anytype) z.Flow {
                    return dest.push(item + amount);
                }
            };
        }
    };
    const generic = z.genericStream(Offset.make, @as(u8, 5));
    const typed = generic.of(u32);
    const tagged = generic.withMeta(.{ .label = "custom" }).of(u32);
    try std.testing.expect(!@hasDecl(generic, "Input"));
    try std.testing.expect(!@hasDecl(generic, "Output"));
    try expect(typed, generic.of(u32));
    try expect(u32, typed.Input);
    try expect(u16, generic.of(u16).Input);
    try string("factory", typed.Spec.meta.label);
    try std.testing.expect(!@hasField(@TypeOf(typed.meta), "label"));
    try string("custom", tagged.meta.label);
    try expect(0, @sizeOf(generic));
    try expect(0, @sizeOf(typed));
    var sink: Sink = .{};
    var live = tagged.init(.{}, &sink);
    try expect(@TypeOf(typed.init(.{}, &sink)), @TypeOf(live));
    try expect(2, @typeInfo(@TypeOf(live)).@"struct".field_types.len);
    try expect(@sizeOf(*Sink), @sizeOf(@TypeOf(live)));
    _ = live.push(37);
    live.finish();
    try expect(42, sink.amount);
}

const ex = @import("compile_fail/support.zig");

fn never(_: type, comptime _: anytype) type {
    @compileError("factory was evaluated");
}

test "inspecting a declaration never needs a specialization" {
    const op = z.genericStream(never, .{}).withMeta(.{ .key = "unused" });
    const pipe = z.pipe(.{ ex.source, op, ex.sink });
    const app = z.app(.{pipe});
    try std.testing.expectEqualStrings("unused", app.declaration[0].stream.params.children[1].meta.key);
    try std.testing.expectEqual(1, app.plan.jobs.len);
}

test "even a plan need not validate input or End until run" {
    const incomplete = z.app(.{ex.source});
    const no_source = z.app(.{ex.sink});
    try std.testing.expectEqual(1, incomplete.plan.jobs.len);
    try std.testing.expectEqual(1, no_source.plan.jobs.len);
}

test "init resolves a signature without analyzing an unused push body" {
    const S = z.stream(struct {
        const Self = @This();
        pub const Input = u32;
        pub const Output = z.End;
        pub fn push(_: *Self, _: Input, _: void) z.Flow {
            @compileError("push body was evaluated");
        }
    });
    _ = S.of(u32).init(.{}, {});
}

test "nested folds finish once left to right and stop before the external destination" {
    const a = z.fold(1, sum);
    const b = z.fold(2, sum);
    const c = z.fold(4, sum);
    const d = z.fold(8, sum);
    const left = z.pipe(.{ a, b });
    const right = z.pipe(.{ c, d });
    const shapes = .{
        z.pipe(.{ a, b, c, d }),
        z.pipe(.{ left, right }),
        z.pipe(.{ z.pipe(.{ left, c }), d }),
        z.pipe(.{ a, z.pipe(.{ b, right }) }),
        z.pipe(.{ z.pipe(.{left}), .{ c, d } }),
    };
    inline for (shapes) |P| {
        var sink: Sink = .{};
        var live = P.of(u32).init(.{}, &sink);
        _ = live.push(16);
        try expect(0, sink.amount);
        live.finish();
        try expect(31, sink.amount);
        try expect(0, sink.finishes);
        try expect(@sizeOf(@TypeOf(shapes[0].of(u32).init(.{}, &sink))), @sizeOf(@TypeOf(live)));
    }
}

test "a single child keeps its label when the parent specializes" {
    const child = z.fold(1, sum).withMeta(.{ .name = "child" });
    const parent = z.pipe(.{child});
    try std.testing.expect(!@hasField(@TypeOf(parent.meta), "name"));
    try std.testing.expect(!@hasField(@TypeOf(parent.of(u32).meta), "name"));
    const named = parent.withMeta(.{ .name = "parent" });
    try string("parent", named.of(u32).meta.name);
    try string("child", named.params.children[0].of(u32).meta.name);
    try expect(@TypeOf(parent.of(u32).init(.{}, Sink{})), @TypeOf(named.of(u32).init(.{}, Sink{})));
}

test "child metadata and structure stay independent even through a one-child specialization" {
    const Child = struct {
        const Self = @This();
        pub const meta = .{ .label = "spec" };
        pub const Output = z.End;
        pub fn push(_: *Self, _: u32, _: void) z.Flow {
            return .done;
        }
    };
    const child = z.stream(Child);
    const p = z.pipe(.{child});
    const q = p.withMeta(.{ .label = "first" }).withMeta(.{ .children = "label" });
    try string("spec", child.meta.label);
    try string("spec", child.of(u32).meta.label);
    try std.testing.expect(!@hasField(@TypeOf(p.of(u32).meta), "label"));
    try string("label", q.meta.children);
    try string("label", q.of(u32).meta.children);
    try expect(child, q.params.children[0]);
    try expect(@TypeOf(p.of(u32).init(.{}, {})), @TypeOf(q.of(u32).init(.{}, {})));
}
