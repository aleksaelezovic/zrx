const std = @import("std");
const z = @import("zrx");
const perf = z.ext.perf;
const support = @import("support.zig");
const io = std.testing.io;
const equal = std.testing.expectEqual;
const expectError = std.testing.expectError;
const expect = std.testing.expect;

test "worker copies flush local counts and queued batches emit a final short batch" {
    const app = z.program(z.range(u32, 0, 10), .{
        z.concurrent(2, .{z.map(z.ext.math.add(1))}),
        z.queue(7),
        z.batch(4),
        z.drain(),
    });
    const l = perf.layout(app, @TypeOf(.{io}));
    try equal(2, l.stage("concurrent").workers.?);
    try equal(28, l.stage("queue").queue.?.inline_bytes);
    try equal(16, l.stage("batch").storage_bytes);
    var profile: perf.Report(@TypeOf(app)) = .{};
    try support.run(perf.measured(app), .{ io, &profile });
    try equal(10, profile.stage("map").pushes);
    try equal(2, profile.stage("map").finished);
    try equal(10, profile.stage("queue").pushes);
    try equal(3, profile.stage("drain").pushes);
    var buf: [8192]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    try profile.write(&out, .succeeded);
    const data = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, out.buffered(), .{});
    defer data.deinit();
    const stages = data.value.object.get("stages").?.array.items;
    try equal(3, stages[3].object.get("next_pushes").?.integer);
    try expect(stages[1].object.get("next_pushes").? == .null);
    out.end = 0;
    try l.write(&out);
    const layout_doc = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, out.buffered(), .{});
    defer layout_doc.deinit();
    try equal(5, layout_doc.value.object.get("stages").?.array.items.len);
}
test "static layout counts inline slots only once, distinguishes borrowed storage and specializes after map" {
    var slots: [3]u16 = undefined;
    const F = struct {
        fn wider(x: u16) u64 {
            return x;
        }
    };
    const app = z.program(z.range(u16, 0, 2), .{ z.queue(&slots), z.map(F.wider), z.queue(5), z.batch(3), z.drain() });
    var profile: perf.Report(@TypeOf(app)) = .{};
    const layout = perf.layout(app, @TypeOf(.{io}));

    try equal(2, layout.stages[0].queue.?.slot_bytes);
    try equal(0, layout.stages[0].queue.?.inline_bytes);
    try equal(.caller_owned, layout.stages[0].queue.?.storage);
    try equal(40, layout.stages[2].queue.?.inline_bytes);
    try equal(24, layout.stages[3].storage_bytes);

    try expect(layout.stages[2].input == u64);

    try support.run(perf.measured(app), .{ io, &profile });
    try equal(2, profile.samples[0].pushes);
    try equal(1, profile.samples[4].pushes);
}

test "systems retain defaults, narrow slices and distinguish duplicated declarations" {
    const values = [_]u32{ 1, 2, 3, 4 };
    var seen: support.Recorder(u32) = .{};
    const app = z.system(.{
        z.program(z.fromSlice(&values), .{ z.skip(1), z.take(2), z.forEach(support.record(u32)) }).provide(.{&seen}),
        z.system(.{z.program(z.range(u32, 0, 5), .{z.branch(.{ .{ z.queue(1), z.drain() }, .{z.drain()} })})}),
    });
    var profile: perf.Report(@TypeOf(app)) = .{};
    const layout = perf.layout(app, @TypeOf(.{io}));
    try equal(2, layout.programs.len);
    try equal(1, layout.stages[3].program);
    try support.run(perf.measured(app), .{ io, &profile });
    try seen.expect(&.{ 2, 3 });
    try equal(1, profile.samples[0].narrowed);
    try equal(1, profile.samples[1].narrowed);
    try equal(0, profile.samples[0].pushes);
    try equal(2, profile.samples[2].pushes);
    try equal(5, profile.samples[5].pushes);
    try equal(5, profile.samples[6].pushes);
}

fn failOne(x: u32) error{Odd}!u32 {
    if (x == 1) return error.Odd;
    return x;
}

test "recover sees the propagating error and a route sees early success" {
    const app = z.program(z.range(u32, 0, 8), .{
        z.recover(error{Odd}, .{z.drain()}),
        z.map(failOne),
        z.route(.{
            z.when(z.eq(0), .{z.map(z.ext.math.add(1))}),
            z.otherwise(.{z.map(z.ext.math.add(1))}),
        }),
        z.take(2),
        z.drain(),
    });
    var profile: perf.Report(@TypeOf(app)) = .{};
    perf.measured(app).run(.{&profile});
    try equal(1, profile.samples[1].pushes);
    try equal(3, profile.samples[2].pushes);
    try equal(1, profile.samples[4].pushes);
    try equal(1, profile.samples[5].pushes);
    try equal(1, profile.samples[6].finished);
    try equal(2, profile.samples[7].pushes);
}

test "one local binding per item, failures still reach rescue" {
    const F = struct {
        fn add(delta: u16, x: u32) u32 {
            return x + delta;
        }
    };
    const app = z.program(z.range(u32, 0, 2), .{
        z.using(z.constant(.{@as(u16, 1)}), .{z.map(F.add)}),
        z.map(failOne),
        z.drain(),
    });
    var profile: perf.Report(@TypeOf(app)) = .{};
    try expectError(error.Odd, support.run(perf.measured(app), .{&profile}));
    try equal(0, profile.samples[1].pushes);
    try equal(1, profile.samples[2].started);
    try equal(0, profile.samples[2].finished);
    var data: [4096]u8 = undefined;
    var out = std.Io.Writer.fixed(&data);
    try profile.write(&out, .failed);
    const doc = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, out.buffered(), .{});
    defer doc.deinit();
    try expect(doc.value.object.get("partial").?.bool);
    try expect(doc.value.object.get("elapsed_ns") == null);
}

test "a cooperative source can stop behind a queued branch and a pool" {
    const F = struct {
        fn produce(stop: z.Stop, clock: std.Io, out: anytype) !void {
            if (try out.push(1) == .more) try stop.wait(clock);
        }
    };
    const app = z.program(z.fromProducer(u32, F.produce), .{z.branch(.{
        .{ z.queue(1), z.take(1), z.drain() },
        .{ z.concurrent(1, .{z.take(1)}), z.drain() },
    })});
    var profile: perf.Report(@TypeOf(app)) = .{};
    _ = perf.layout(app, @TypeOf(.{io}));
    try support.run(perf.measured(app), .{ io, &profile });
    try equal(1, profile.samples[3].pushes);
    try equal(1, profile.samples[6].pushes);
}

test "a timed boundary drains pending input and reports the downstream push" {
    const app = z.program(z.range(u32, 0, 1), .{ z.batchWithin(2, .fromSeconds(10)), z.drain() });
    var profile: perf.Report(@TypeOf(app)) = .{};
    _ = perf.layout(app, @TypeOf(.{io}));
    try support.run(perf.measured(app), .{ io, &profile });
    try equal(1, profile.samples[0].pushes);
    try equal(1, profile.samples[1].pushes);
}

test "request pipelines specialize the child environment of serve" {
    const http = z.ext.http;
    var peer: std.Io.Reader = .fixed("GET / HTTP/1.1\r\nHost: test\r\n\r\n");
    var buffer: [512]u8 = undefined;
    var out: std.Io.Writer.Discarding = .init(&buffer);
    const transport: http.Transport = .{ .reader = &peer, .writer = &out.writer };
    const app = z.program(z.fromValue(transport), .{http.serve(.{http.status(.no_content)})});
    var profile: perf.Report(@TypeOf(app)) = .{};
    try support.run(perf.measured(app), .{&profile});
    const layout = perf.layout(app, @TypeOf(.{}));
    try checkLayout(layout, .{
        .{ "http.serve", http.Transport, z.End },
        .{ "http.status", http.Request, z.End },
    });
    try equal(1, profile.samples[1].pushes);
}

test "a report needs no bindings and no stage type to determine its size" {
    const Opaque = struct {
        pub const zrx_operator = "unknown";
        pub fn Stage(_: type, _: type) type {
            @compileError("report specialized a stage");
        }
    };
    const work = z.program(z.range(u8, 0, 0), .{Opaque{}});
    const report: perf.Report(@TypeOf(work)) = .{};
    try equal(@sizeOf(perf.Sample), @sizeOf(@TypeOf(report)));
    try equal(0, report.stage("unknown").started);
}

test "a handled failure can abandon a nested instance even though the run succeeds" {
    const F = struct {
        fn source(x: u32) @TypeOf(z.fromValue(x)) {
            return z.fromValue(x);
        }
    };
    const app = z.program(z.range(u32, 0, 3), .{ z.recover(error{Odd}, .{z.drain()}), z.each(F.source, .{z.map(failOne)}), z.drain() });
    var report: perf.Report(@TypeOf(app)) = .{};
    try support.run(perf.measured(app), .{&report});
    try equal(3, report.stage("map").started);
    try equal(2, report.stage("map").finished);
    var buf: [4096]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    try report.write(&out, .succeeded);
    try expect(std.mem.indexOf(u8, out.buffered(), "\"partial\":true") != null);
}

test "worker-local folds each finish once even with fewer inputs than workers" {
    const app = z.program(z.range(u32, 0, 2), .{ z.concurrent(4, .{z.fold(0, z.ext.math.count)}), z.drain() });
    var report: perf.Report(@TypeOf(app)) = .{};
    try support.run(perf.measured(app), .{ io, &report });
    try equal(4, report.stage("fold").started);
    try equal(4, report.stage("fold").finished);
    try equal(2, report.stage("fold").pushes);
    try equal(4, report.stage("drain").pushes);
}

test "layout resolves resource output without acquiring, measured run honors an override" {
    const Seen = support.Recorder(u32);
    const F = struct {
        fn get(seen: *Seen) u16 {
            seen.add(123);
            return 7;
        }
        fn plus(delta: u16, x: u32) u32 {
            return delta + x;
        }
    };
    var seen: Seen = .{};
    const app = z.program(z.range(u32, 0, 2), .{ z.map(F.plus), z.forEach(support.record(u32)) }).provide(.{z.resource(F.get, null)});
    const deps = .{&seen};
    const l = perf.layout(app, @TypeOf(deps));
    try expect(l.stage("map").input == u32);
    try equal(0, seen.len);
    var report: perf.Report(@TypeOf(app)) = .{};
    try support.run(perf.measured(app), deps ++ .{ @as(u16, 10), &report });
    try seen.expect(&.{ 10, 11 });
    try equal(2, report.stage("forEach").pushes);
}

// An external composite opts in using public facts. Its threshold must
// survive replacing the child, and the graph still treats it as opaque.
fn Gate(P: type) type {
    return struct {
        const Op = @This();
        pub const zrx_operator = "gate";
        pub const zrx_meta = .{ .zrx = .{ .subpipes = .{ .get = children, .replace = replace } } };
        threshold: u32,
        child: P,
        fn children(op: Op) struct { P } {
            return .{op.child};
        }
        fn replace(op: Op, parts: anytype) Gate(@TypeOf(parts[0])) {
            return .{ .child = parts[0], .threshold = op.threshold };
        }
        pub fn Stage(Env: type, In: type) type {
            const C = P.Stage(Env, In);
            return struct {
                pub const Output = C.Output;
                pub const zrx_meta = .{ .zrx = .{ .chains = &[_]type{C} } };
                threshold: u32,
                chain: C,
                pub fn init(self: *@This(), op: *const Op, env: Env) void {
                    self.threshold = op.threshold;
                    self.chain.init(&op.child, env);
                }
                pub fn push(self: *@This(), item: In, down: anytype) !z.Flow {
                    if (item < self.threshold) return .more;
                    return self.chain.push(item, down);
                }
                pub fn finish(self: *@This(), down: anytype) !void {
                    try self.chain.finish(down);
                }
            };
        }
    };
}

test "third-party composites preserve settings, child effects and graph identity" {
    var seen: support.Recorder(u32) = .{};
    const child = z.pipe(.{z.map(z.ext.math.add(1))});
    const gate: Gate(@TypeOf(child)) = .{ .threshold = 2, .child = child };
    const app = z.program(z.range(u32, 0, 5), .{ gate, z.forEach(support.record(u32)) });
    const l = perf.layout(app, @TypeOf(.{&seen}));
    try expect(l.stage("map").node == null);
    var report: perf.Report(@TypeOf(app)) = .{};
    perf.measured(app).run(.{ &seen, &report });
    try equal(5, report.stage("gate").pushes);
    try equal(3, report.stage("map").pushes);
    try seen.expect(&.{ 3, 4, 5 });
}

fn checkLayout(comptime layout: perf.Layout, comptime rows: anytype) !void {
    try equal(rows.len, layout.stages.len);
    inline for (rows, layout.stages) |row, s| {
        const graph = layout.programs[s.program].graph;
        const node = graph.nodes[s.node orelse return error.NoGraphNode];
        try equal(.operator, node.kind);
        try std.testing.expectEqualStrings(row[0], node.name);
        try std.testing.expectEqualStrings(row[0], s.name);
        try expect(s.input == row[1]);
        try expect(s.output == row[2]);
    }
}

test "attempt keeps success and fallback types in order even when both arms are map" {
    const Failure = z.Failed(error{Odd}, u32);
    const F = struct {
        fn fallback(_: Failure) u32 {
            return 99;
        }
    };
    const app = z.program(z.range(u32, 0, 3), .{
        z.attempt(.{z.map(failOne)}, error{Odd}, .{z.map(F.fallback)}),
        z.drain(),
    });
    const layout = perf.layout(app, @TypeOf(.{}));
    try checkLayout(layout, .{
        .{ "attempt", u32, u32 },
        .{ "map", u32, u32 },
        .{ "map", Failure, u32 },
        .{ "drain", u32, z.End },
    });
    const attempt = app.pipe.ops[0];
    const parts = z.meta.facts(@TypeOf(attempt)).subpipes.get(attempt);
    inline for (parts, .{ failOne, F.fallback }, 1..) |part, handler, i| {
        const Op = @TypeOf(z.map(handler));
        try expect(@TypeOf(part.ops[0]) == Op);
        try expect(layout.programs[0].graph.nodes[layout.stages[i].node.?].declaration.? == Op);
    }
    const Report = perf.Report(@TypeOf(app));
    var report: Report = .{};
    perf.measured(app).run(.{&report});
    try std.testing.expectEqualSlices(usize, &.{ 1, 2 }, layout.indices("map"));
    try std.testing.expectEqualSlices(usize, layout.indices("map"), Report.indices("map"));
    for (Report.indices("map"), [_]usize{ 3, 1 }) |i, n| try equal(n, report.samples[i].pushes);
}

test "branch and route keep their distinct child types and declaration order" {
    const Found = z.Found(u16, u32);
    const F = struct {
        fn find(_: u32) ?u16 {
            return 7;
        }
        fn found(x: Found) u64 {
            return x.found;
        }
        fn widen(x: u32) u64 {
            return x;
        }
        fn small(_: u32) u8 {
            return 1;
        }
    };
    const app = z.program(z.range(u32, 0, 3), .{z.branch(.{
        .{ z.route(.{ z.when(F.find, .{z.map(F.found)}), z.otherwise(.{z.map(F.widen)}) }), z.drain() },
        .{ z.map(F.small), z.drain() },
    })});
    const layout = perf.layout(app, @TypeOf(.{}));
    try checkLayout(layout, .{
        .{ "branch", u32, z.End }, .{ "route", u32, u64 },
        .{ "map", Found, u64 },    .{ "map", u32, u64 },
        .{ "drain", u64, z.End },  .{ "map", u32, u8 },
        .{ "drain", u8, z.End },
    });
}

test "worker, local binding, recovery and per-item source specialize their own children" {
    const F = struct {
        fn source(_: u32) @TypeOf(z.fromValue(@as(u16, 1))) {
            return z.fromValue(@as(u16, 1));
        }
        fn widen(delta: u8, x: u16) u64 {
            return x + @as(u64, delta);
        }
    };
    const Tagged = z.Tagged(u32, u64);
    const app = z.program(z.range(u32, 0, 3), .{
        z.concurrent(2, .{
            z.recover(error{Odd}, .{z.drain()}),
            z.map(failOne),
            z.each(F.source, .{z.using(z.constant(.{@as(u8, 1)}), .{z.map(F.widen)})}),
        }),
        z.drain(),
    });
    const layout = perf.layout(app, @TypeOf(.{io}));
    try checkLayout(layout, .{
        .{ "concurrent", u32, Tagged },                 .{ "recover", u32, u32 },
        .{ "drain", z.Failed(error{Odd}, u32), z.End }, .{ "map", u32, u32 },
        .{ "each", u32, Tagged },                       .{ "using", u16, u64 },
        .{ "map", u16, u64 },                           .{ "drain", Tagged, z.End },
    });
    var report: perf.Report(@TypeOf(app)) = .{};
    try support.run(perf.measured(app), .{ io, &report });
    try equal(2, report.stage("using").finished);
    try equal(2, report.samples[6].pushes);
}

const Sink = struct {
    fail: bool,
    pub const zrx_operator = "sink";
    pub fn Stage(comptime Env: type, comptime In: type) type {
        return struct {
            pub const Output = z.End;
            fail: bool,
            pub fn init(self: *@This(), op: *const Sink, _: Env) void {
                self.* = .{ .fail = op.fail };
            }
            pub fn push(_: *@This(), _: In, _: anytype) !z.Flow {
                return .more;
            }
            pub fn finish(self: *@This(), _: anytype) !void {
                if (self.fail) return error.Last;
            }
        };
    }
};

test "finish failure and success leave identical samples" {
    const good = z.program(z.range(u32, 0, 3), .{ z.map(z.ext.math.add(1)), Sink{ .fail = false } });
    const bad = z.program(z.range(u32, 0, 3), .{ z.map(z.ext.math.add(1)), Sink{ .fail = true } });
    var a: perf.Report(@TypeOf(good)) = .{};
    var b: perf.Report(@TypeOf(bad)) = .{};
    try support.run(perf.measured(good), .{&a});
    try std.testing.expectError(error.Last, support.run(perf.measured(bad), .{&b}));
    try std.testing.expectEqualDeep(a.samples, b.samples);
    var buffer: [1024]u8 = undefined;
    var out = std.Io.Writer.fixed(&buffer);
    try b.write(&out, .failed);
    const doc = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, out.buffered(), .{});
    defer doc.deinit();
    const root = doc.value.object;
    try std.testing.expectEqualStrings("failed", root.get("outcome").?.string);
    try expect(!root.get("partial").?.bool);
    try equal(3, root.get("stages").?.array.items[0].object.get("next_pushes").?.integer);

    try support.run(perf.measured(good), .{&a});
    try equal(6, a.samples[0].pushes);
    a = .{};
    try support.run(perf.measured(good), .{&a});
    try equal(3, a.samples[0].pushes);
}

test "a failed run retains counts from previously finished per-item instances" {
    const F = struct {
        fn source(x: u32) @TypeOf(z.fromValue(x)) {
            return z.fromValue(x);
        }
    };
    const app = z.program(z.range(u32, 0, 3), .{ z.each(F.source, .{z.map(failOne)}), z.drain() });
    var report: perf.Report(@TypeOf(app)) = .{};
    try expectError(error.Odd, support.run(perf.measured(app), .{&report}));
    const child = report.stage("map");
    try equal(0, report.stage("each").finished);
    try equal(2, child.started);
    try equal(1, child.finished);
    try equal(1, child.pushes);
}
