const std = @import("std");
const z = @import("zrx");
const proof = z.ext.proof;
const math = z.ext.math;
const support = @import("support.zig");
const expect = std.testing.expect;
const source = z.fromValue(@as(u8, 5));

const assert = proof.assert;
const fits = proof.fits;
const ten = z.filter(z.ge(10));
const five = z.filter(z.ge(5));
const minimum = assert(z.ge(10));

fn even(n: u32) bool {
    return n % 2 == 0;
}

fn identity(n: u32) u32 {
    return n;
}

test "a compose group is one opaque step and later claims still need evidence" {
    const F = struct {
        fn choose(value: u8, _: u8) u8 {
            return value;
        }
    };
    const group = .{ z.constant(0), z.ext.collections.itself };
    const unproven = z.compose(.{ group, F.choose, fits(math.sub(1)) });
    const app = z.program(source, .{ z.filter(z.ge(1)), z.map(unproven), z.drain() });
    const findings = proof.reportWith(app, .{});
    try expect(findings.len == 2);
    try expect(findings[0].kind == .unsupported and findings[0].step == 0);
    try expect(findings[1].required and findings[1].step == 1 and findings[1].status != .proven);
    const proven = z.compose(.{ group, F.choose, math.div(2), fits(math.add(1)) });
    var seen: support.Recorder(u8) = .{};
    z.program(source, .{ z.map(proven), z.forEach(support.record(u8)) }).run(.{&seen});
    try seen.expect(&.{1});
}

const Custom = struct {
    pub const zrx_operator = "filter";
    pub const zrx_meta = .{ .zrx = .{ .handler = z.ge(@as(u32, 99)) } };

    pub fn Stage(_: type, In: type) type {
        return struct {
            pub const Output = In;

            pub fn push(_: *@This(), item: In, down: anytype) !z.Flow {
                if (zrx_meta.zrx.handler.call(.{}, .{item})) return down.push(item);
                return .more;
            }

            pub fn finish(_: *@This(), down: anytype) !void {
                _ = try down.push(@as(In, 0));
            }
        };
    }
};

fn record(saw_zero: *bool, n: u32) void {
    if (n == 0) saw_zero.* = true;
}

test "claims are positional even between identical sinks" {
    const app = z.program(source, .{z.branch(.{
        .{ five, assert(z.ge(5)), z.drain() },
        .{ ten, minimum, z.drain() },
    })});
    const findings = proof.report(app);
    try expect(findings.len == 2);
    try expect(findings[0].node != findings[1].node and findings[1].arm == 1);
    app.run(.{});
}

fn scalar(comptime left: anytype, comptime right: anytype) proof.Finding {
    const app = z.program(z.fromValue(@as(u32, 5)), .{
        z.route(.{ z.when(even, left), z.otherwise(right) }),
        minimum,
        z.drain(),
    });
    const findings = proof.report(app);
    return findings[findings.len - 1];
}

test "rejoin retains weaker bound and names the responsible arm and step" {
    try expect(scalar(.{ten}, .{ ten, z.take(2) }).status == .proven);
    const left = scalar(.{five}, .{ten});
    try expect(left.status == .unproven and left.arm == 0 and left.cause == 3);
    const right = scalar(.{ten}, .{five});
    try expect(right.status == .unproven and right.arm == 1 and right.cause == 5);
    const unseen = scalar(.{ten}, .{ ten, z.map(identity) });
    try expect(unseen.status == .unknown and unseen.arm == 1 and unseen.cause == 6);
    try expect(scalar(.{ten}, .{ ten, z.map(identity), ten }).status == .proven);
}

test "a real predicate and operator name do not constrain finish" {
    const finding = scalar(.{ ten, Custom{} }, .{ten});
    try expect(finding.status == .unknown and finding.arm == 0);
    const app = z.program(z.fromSlice(&[_]u32{}), .{
        z.route(.{ z.when(even, .{ ten, Custom{} }), z.otherwise(.{ten}) }),
        z.forEach(record),
    });
    var zero = false;
    try support.run(app, .{&zero});
    try expect(zero);
}

test "weak arm really emits five" {
    var out: support.Recorder(u32) = .{};
    const app = z.program(z.fromValue(@as(u32, 5)), .{
        z.route(.{ z.when(even, .{ten}), z.otherwise(.{five}) }),
        z.forEach(support.record(u32)),
    });
    app.run(.{&out});
    try out.expect(&.{5});
}

test "report lists every claim before run including the exact composition step" {
    const app = z.program(source, .{
        z.map(z.compose(.{ fits(math.add(1)), z.compose(.{ fits(math.sub(4)), fits(math.mul(2)) }) })),
        minimum,
        z.drain(),
    });
    const findings = proof.report(app);
    try expect(findings.len == 4);
    for (findings[0..3], 0..) |f, i| {
        try expect(f.required and f.status == .unproven and f.step == i);
    }
    try expect(findings[3].required and findings[3].status == .unproven);
}

test "plain and checked steps are advisory unless claimed" {
    inline for (.{ math.add(1), math.checked.add(1) }) |inc| {
        const app = z.program(source, .{ z.map(inc), z.drain() });
        const finding = proof.report(app)[0];
        try expect(!finding.required and finding.status == .unproven);
        try support.run(app, .{});
    }
    const bad = z.program(z.fromValue(@as(u8, 255)), .{ z.map(math.checked.add(1)), z.drain() });
    try std.testing.expectError(error.Overflow, support.run(bad, .{}));
}

const Pair = struct { cents: i64, other: i64 };
const invoice = z.fromValue(Pair{ .cents = 10_000, .other = 2 });
const cents = z.field(.cents);
const large = z.compose(.{ cents, z.ge(10_000) });

test "two projected fields and nested composition" {
    const app = z.program(invoice, .{
        z.filter(large),
        z.filter(z.compose(.{ z.field(.other), z.eq(2) })),
        assert(large),
        assert(z.compose(.{ z.field(.other), z.eq(2) })),
        z.map(z.compose(.{ cents, z.compose(.{fits(math.sub(250))}) })),
        assert(z.ge(9750)),
        z.drain(),
    });
    app.run(.{});
    const wrong = z.program(invoice, .{
        z.filter(large),
        z.map(z.compose(.{ z.field(.other), fits(math.sub(250)) })),
        z.drain(),
    });
    try expect(proof.report(wrong)[0].status == .unproven);
}

test "signed endpoints, nonmonotone transforms and checked negation" {
    const app = z.program(z.fromValue(@as(i8, -4)), .{
        z.filter(z.gt(-6)),
        z.takeWhile(z.le(12)),
        z.map(z.compose(.{ fits(math.neg), fits(math.mul(@as(i8, 3))), fits(math.div(2)) })),
        assert(z.all(.{ z.ge(-18), z.le(7) })),
        z.map(fits(math.mod(7))),
        assert(z.all(.{ z.ge(0), z.lt(7) })),
        z.map(fits(math.pow(2))),
        assert(z.le(36)),
        z.drain(),
    });
    app.run(.{});
    inline for (.{ math.neg, math.checked.neg, math.div(-1), math.pow(2) }) |op| {
        const g = z.program(z.fromValue(@as(i64, 0)), .{ z.map(op), z.drain() });
        try expect(proof.report(g)[0].status == .unproven);
    }
    z.program(z.fromValue(@as(i8, -128)), .{
        z.filter(z.eq(-128)), z.map(fits(math.abs)), assert(z.eq(128)), z.drain(),
    }).run(.{});
}

test "reaching otherwise proves the complement, dropped inputs would violate the bound" {
    const nested = z.route(.{
        z.when(z.le(2), .{z.map(fits(math.add(10)))}),
        z.when(z.ge(10), .{z.skip(0)}),
    });
    const app = z.program(source, .{
        z.route(.{
            z.when(z.lt(50), .{nested}),
            z.otherwise(.{z.map(fits(math.sub(40)))}),
        }),
        minimum,
        z.forEach(support.record(u8)),
    });
    var seen: support.Recorder(u8) = .{};
    app.run(.{&seen});
    try seen.expect(&.{});
}

fn note(_: u8) void {}
fn failed(_: z.Failed(error{Nope}, u8)) void {}

test "probe cases preserve bounds in push and finish" {
    inline for (.{
        z.tap(note),                                             z.queue(4),                                                                         z.recover(error{Nope}, .{z.forEach(failed)}),
        z.ext.collections.distinct(8, z.ext.collections.itself), z.pipe(.{ z.batch(4), z.flatten() }),                                               z.ext.collections.takeLast(3),
        z.ext.time.throttle(.fromSeconds(1)),                    z.ext.collections.sorted(8, z.ext.collections.ascending(z.ext.collections.itself)), z.ext.collections.top(3, z.ext.collections.ascending(z.ext.collections.itself)),
        z.debounce(.fromSeconds(1)),                             z.pipe(.{ z.batchWithin(4, .fromSeconds(1)), z.flatten() }),
    }) |middle| {
        const app = z.program(z.fromValue(@as(u8, 15)), .{
            ten, middle, minimum, z.forEach(support.record(u8)),
        });
        var seen: support.Recorder(u8) = .{};
        try support.run(app, .{ std.testing.io, &seen });
        try seen.expect(&.{15});
    }
}

test "predicates, clamp, and runtime require establish facts" {
    inline for (.{
        z.filter(z.not(z.lt(10))),
        z.filter(z.all(.{ z.ge(10), z.le(99) })),
        z.filter(z.any(.{ z.ge(20), z.eq(11) })),
        z.map(math.clamp(10, 100)),
        z.map(z.require(z.ge(10), error.Invalid)),
    }) |first| {
        const app = z.program(z.fromValue(@as(u8, 11)), .{ first, minimum, z.map(fits(math.sub(10))), z.drain() });
        try support.run(app, .{});
    }
    const invalid = z.program(source, .{ z.map(z.require(z.ge(30), error.Invalid)), z.map(fits(math.sub(20))), minimum, z.drain() });
    try std.testing.expectError(error.Invalid, support.run(invalid, .{}));
    const weak = z.program(source, .{ z.filter(z.any(.{ z.ge(20), z.eq(5) })), minimum, z.drain() });
    try expect(proof.report(weak)[0].status == .unproven);
}

test "a valid opaque predicate supplies no evidence but another disjunct can suffice" {
    const src = z.fromValue(@as(u32, 5));
    const unknown = z.program(src, .{ assert(z.any(.{ even, z.ge(10) })), z.drain() });
    try expect(proof.report(unknown)[0].status == .unknown);
    try expect(proof.reportWith(unknown, .{})[0].status == .unknown);

    inline for (.{ z.any(.{ even, z.ge(0) }), z.any(.{ z.ge(0), even }) }) |predicate| {
        const app = z.program(src, .{ assert(predicate), z.drain() });
        try expect(proof.reportWith(app, .{})[0].status == .proven);
        app.run(.{});
    }
}

test "opaque predicate is reported where it could have narrowed the range" {
    const app = z.program(z.fromValue(@as(u32, 5)), .{ z.filter(even), minimum, z.drain() });
    const f = proof.report(app);
    try expect(f.len == 2 and f[1].cause == 1);
}

const Pretend = struct {
    pub const zrx_handler = {};
    pub const zrx_meta = z.ge(10).zrx_meta;

    pub fn call(_: anytype, _: anytype) bool {
        return true;
    }
};

const PretendAdd = struct {
    pub const zrx_handler = {};
    pub const zrx_meta = math.add(10).zrx_meta;

    pub fn call(_: anytype, _: anytype) u8 {
        return 0;
    }
};

test "copied metadata cannot confer any rule" {
    const first = z.program(source, .{ z.filter(Pretend), minimum, z.drain() });
    const second = z.program(source, .{ z.filter(z.lt(20)), z.map(PretendAdd), minimum, z.drain() });
    try expect(proof.report(first)[1].status == .unknown);
    try expect(proof.report(second)[1].status == .unknown);
    const Fake = struct {
        pub const zrx_operator = "skip";
        pub const zrx_inspection = @TypeOf(z.skip(0)).zrx_inspection;
    };
    try expect(z.meta.emission(Fake) == .unknown);
}

fn find(n: u8) ?u8 {
    return n;
}

test "finding predicates change the item" {
    const app = z.program(source, .{ ten, z.route(.{z.when(find, .{ minimum, z.drain() })}) });
    const required = z.program(source, .{ ten, z.map(z.require(find, error.Missing)), minimum, z.drain() });
    try expect(proof.report(app)[0].status == .unknown);
    try expect(proof.report(required)[0].status == .unknown);
}

fn fallback(_: z.Failed(error{Invalid}, u8)) u8 {
    return 10;
}
fn children(n: u8) @TypeOf(source) {
    return z.fromValue(n);
}
test "proof follows nested graph paths with and without a task boundary" {
    const app = z.program(source, .{
        z.attempt(.{z.map(z.require(z.ge(10), error.Invalid))}, error{Invalid}, .{ z.map(fallback), ten, minimum }),
        minimum,
        z.using(z.constant(.{}), .{minimum}),
        z.concurrent(2, .{ minimum, z.map(fits(math.sub(10))) }),
        assert(z.le(245)),
        z.each(children, .{ assert(z.ge(0)), z.map(math.clamp(10, 30)), minimum }),
        z.drain(),
    });
    try support.run(app, .{std.testing.io});
    const http = z.ext.http;
    const server = z.program(http.connections(), .{http.serve(.{ assert(http.method(.GET)), http.status(.ok) })});
    const f = proof.report(server);
    try expect(f[0].required and f[0].status == .unknown);
}

test "declared bounds hold independently of the provided runtime slice" {
    var data = [_]u8{ 0, 9, 10, 100, 255 };
    const app = z.program(z.fromSlice(&data), .{
        z.route(.{ z.when(z.ge(100), .{z.map(fits(math.sub(20)))}), z.otherwise(.{ten}) }),
        minimum,
        z.forEach(support.record(u8)),
    });
    var seen: support.Recorder(u8) = .{};
    const bound = app.provide(.{&seen});
    for (proof.report(bound)) |f| try expect(f.status == .proven);
    z.system(.{bound}).run(.{});
    try seen.expect(&.{ 10, 80, 235 });
}

test "a later comparison restores a bound after an opaque handler" {
    const app = z.program(z.fromValue(@as(u32, 7)), .{ ten, z.map(identity), ten, minimum, z.drain() });
    const f = proof.report(app);
    try expect(f[0].status == .unknown and !f[0].required);
    try expect(f[1].status == .proven and f[1].required);
    app.run(.{});
}

test "successful arithmetic claims agree with every i4 input" {
    const app = z.program(z.testing.every(i4), .{
        z.filter(z.all(.{ z.ge(-3), z.lt(4) })),
        z.map(z.compose(.{ fits(math.mul(-2)), fits(math.add(1)) })),
        assert(z.ge(-5)),
        assert(z.le(7)),
        z.forEach(support.record(i4)),
    });
    var seen: support.Recorder(i4) = .{};
    app.run(.{&seen});
    try seen.expect(&.{ 7, 5, 3, 1, -1, -3, -5 });
}

test "advisories report the actual refund risk independently of a journal branch" {
    const Kind = enum { sale, refund };
    const Order = struct { cents: i64, kind: Kind };
    const app = z.program(z.fromValue(Order{ .cents = 300, .kind = .sale }), .{
        z.branch(.{
            .{z.drain()},
            .{ z.route(.{
                z.when(z.compose(.{ z.field(.kind), z.eq(Kind.refund) }), .{z.map(z.compose(.{ cents, math.neg }))}),
                z.when(large, .{z.map(z.compose(.{ cents, math.sub(250) }))}),
                z.otherwise(.{z.map(cents)}),
            }), z.drain() },
        }),
    });
    const f = proof.report(app);
    try expect(f[0].status == .unproven and f[0].arm == 0);
    try expect(f[1].status == .proven and f[1].arm == 1);
    app.run(.{});
}

test "arithmetic classifications agree with a wider loop over every i4 input" {
    // Each expression is repeated in i16, independently of the analyzer.
    inline for (.{
        math.add(2), math.sub(2), math.mul(-2), math.div(-1), math.mod(3),
        math.neg,    math.abs,    math.pow(2),  math.pow(3),  math.clamp(-4, 2),
    }, 0..) |op, index| {
        inline for (.{ .{ -8, 7 }, .{ -3, 3 }, .{ -7, -5 }, .{ 1, 2 } }) |bounds| {
            const low = bounds[0];
            const high = bounds[1];
            const app = z.program(z.fromValue(@as(i4, 0)), .{
                z.filter(z.all(.{ z.ge(low), z.le(high) })),
                z.map(fits(op)),
                z.drain(),
            });
            var safe = true;
            var x: i16 = low;
            while (x <= high) : (x += 1) {
                const result: i16 = switch (index) {
                    0 => x + 2,
                    1 => x - 2,
                    2 => x * -2,
                    3 => -x,
                    4 => @mod(x, 3),
                    5 => -x,
                    6 => if (x < 0) -x else x,
                    7 => x * x,
                    8 => x * x * x,
                    9 => @min(@max(x, -4), 2),
                    else => unreachable,
                };
                if (result < -8 or result > (if (index == 6) @as(i16, 15) else 7)) safe = false;
            }
            const f = proof.report(app)[0];
            try expect(f.required and (f.status == .proven) == safe);
        }
    }
}

test "a reusable pipe is checked with the input of each occurrence" {
    const price = z.pipe(.{ minimum, z.map(fits(math.sub(10))) });
    const valid = z.program(source, .{ ten, price, z.drain() });
    valid.run(.{});
    const other = z.program(source, .{ five, price, z.drain() });
    const f = proof.report(other);
    try expect(f.len == 2 and f[0].status == .unproven and f[1].status == .unproven);
}

test "a new guard restores an integer range without trusting earlier operators" {
    inline for (.{ Custom{}, z.scan(@as(u32, 0), math.sum), z.fold(@as(u32, 0), math.sum) }) |op| {
        inline for (.{ ten, z.map(z.require(z.ge(10), error.Low)) }) |guard| {
            const app = z.program(z.fromValue(@as(u32, 101)), .{
                op, guard, minimum, z.map(fits(math.sub(10))), z.drain(),
            });
            if (@TypeOf(op) != Custom) try expect(proof.report(app)[1].status == .proven);
            const f = proof.reportWith(app, .{});
            try expect(f.len == 3 and f[0].kind == .unsupported);
            try expect(f[1].status == .proven and f[2].status == .proven);
            // Custom also pushes a zero during finish. The runtime guard handles it.
            if (@TypeOf(op) == Custom and @TypeOf(guard) != @TypeOf(ten))
                try std.testing.expectError(error.Low, support.run(app, .{}))
            else
                try support.run(app, .{});
        }
    }
}

const Small = struct {};
const Resize = struct {
    pub const zrx_operator = "resize";
    pub fn Stage(Env: type, _: type) type {
        return struct {
            pub const Output = if (z.di.has(Env, Small)) u8 else u16;
            pub fn push(_: *@This(), _: u32, down: anytype) !z.Flow {
                return down.push(@as(Output, 42));
            }
        };
    }
};

test "bindings determine the range for custom operators including in local paths" {
    const src = z.fromValue(@as(u32, 1));
    const sub = z.pipe(.{ Resize{}, z.filter(z.le(255)), z.map(fits(math.add(1))), z.drain() });
    const app = z.program(src, sub);
    const preview = proof.report(app);
    try expect(preview.len == 2 and preview[1].required and preview[1].status == .unknown);
    const small = proof.reportWith(app, .{Small{}});
    const wide = proof.reportWith(app, .{});
    try expect(small[1].status != .proven and wide[1].status == .proven);
    app.run(.{});
    const scoped = z.program(src, .{z.using(z.constant(.{Small{}}), sub)});
    try expect(proof.reportWith(scoped, .{})[1].status == small[1].status);
    const narrow = z.program(src, .{ Resize{}, z.filter(z.le(254)), z.map(fits(math.add(1))), z.drain() });
    narrow.run(.{Small{}});
}

test "field facts after an opaque stage and each use the actual record type" {
    const Passthrough = struct {
        pub const zrx_operator = "record";
        pub fn Stage(_: type, In: type) type {
            return struct {
                pub const Output = In;
                pub fn push(_: *@This(), item: In, down: anytype) !z.Flow {
                    return down.push(item);
                }
            };
        }
    };
    const app = z.program(invoice, .{
        Passthrough{},                                     z.filter(large),    assert(large),
        z.map(z.compose(.{ cents, fits(math.sub(250)) })), assert(z.ge(9750)), z.drain(),
    });
    const preview = proof.report(app);
    try expect(std.mem.indexOf(u8, preview[preview.len - 2].message, "field access") != null);
    for (proof.reportWith(app, .{})) |f| if (f.required) try expect(f.status == .proven);
    app.run(.{});
    const valid = z.compose(.{ z.field(.item), z.ge(10) });
    const tagged = z.program(source, .{ z.each(children, .{z.skip(0)}), z.filter(valid), assert(valid), z.drain() });
    const early = proof.report(tagged)[0];
    try expect(std.mem.indexOf(u8, early.message, "expects .item >= 10") != null);
    try expect(std.mem.indexOf(u8, early.message, "proof.reportWith") != null);
    try expect(proof.reportWith(tagged, .{})[0].status == .proven);
    tagged.run(.{});
}

test "system reports identify repeated programs by the full member path" {
    const app = z.program(source, .{ five, minimum, z.drain() });
    const sys = z.system(.{ app, z.system(.{ app, app }) });
    inline for (.{ proof.report(sys), proof.reportWith(sys, .{std.testing.io}) }) |f| {
        try expect(f.len == 3);
        try std.testing.expectEqualSlices(usize, &.{0}, f[0].program);
        try std.testing.expectEqualSlices(usize, &.{ 1, 0 }, f[1].program);
        try std.testing.expectEqualSlices(usize, &.{ 1, 1 }, f[2].program);
        try expect(f[2].status == .unproven);
    }
}

test "fits is transparent to handler metadata and graphviz including in compose" {
    const sub = math.sub(20);
    const op = comptime z.map(fits(sub));
    const h = z.meta.handler(@TypeOf(op)).?;
    try expect(h == sub and math.meta.arithmetic(h) != null);
    const composed = z.map(z.compose(.{ cents, fits(sub) }));
    const steps = z.meta.facts(z.meta.handler(@TypeOf(composed)).?).steps;
    try expect(steps[0] == cents and steps[1] == sub);
    const app = comptime z.program(source, .{ op, z.drain() });
    var buf: [2048]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try z.ext.graphviz.write(comptime z.inspect(app), &w);
    try expect(std.mem.indexOf(u8, w.buffered(), "item - 20") != null);
    try expect(proof.report(app)[0].required);
}

test "arm membership and a bound inherited from before dispatch are distinct" {
    const app = z.program(source, .{
        z.map(math.clamp(0, 15)),
        z.route(.{ z.when(z.lt(5), .{z.map(fits(math.sub(10)))}), z.otherwise(.{z.skip(0)}) }),
        z.drain(),
    });
    const f = proof.reportWith(app, .{})[1];
    try expect(f.arm == 0 and f.cause == 1 and f.status == .unproven);
    try expect(std.mem.indexOf(u8, f.message, "map #1 in case") == null);
    try expect(std.mem.indexOf(u8, f.message, "input 0..4, result -10..-6") != null);
}

test "floating arithmetic is outside integer advisories and explicit claims still fail" {
    const src = z.fromValue(@as(f32, 1.5));
    const app = z.program(src, .{ z.map(math.add(1)), z.drain() });
    try expect(proof.report(app).len == 0 and proof.reportWith(app, .{}).len == 0);
    const bad = z.program(src, .{ z.map(fits(math.add(1))), z.drain() });
    try expect(proof.reportWith(bad, .{})[0].status == .unknown);
}

test "every operator owning a sub-pipe exposes all claims to both inspections" {
    const http = z.ext.http;
    const programs = .{
        z.program(source, .{z.branch(.{ .{ minimum, z.drain() }, .{ minimum, z.drain() } })}),
        z.program(source, .{ z.route(.{ z.when(z.ge(1), .{minimum}), z.otherwise(.{minimum}) }), z.drain() }),
        z.program(source, .{ z.using(z.constant(.{}), .{minimum}), z.drain() }),
        z.program(source, .{ z.each(children, .{minimum}), z.drain() }),
        z.program(source, .{ z.concurrent(2, .{minimum}), z.drain() }),
        z.program(source, .{
            z.attempt(.{ minimum, z.map(z.require(z.ge(10), error.Invalid)) }, error{Invalid}, .{ z.map(fallback), minimum }),
            z.drain(),
        }),
        z.program(source, .{
            z.recover(error{Invalid}, .{ z.map(fallback), minimum, z.drain() }),
            z.map(z.require(z.ge(10), error.Invalid)),
            z.drain(),
        }),
        z.program(http.connections(), .{http.serve(.{ assert(http.method(.GET)), http.status(.ok) })}),
    };
    inline for (programs, .{ 2, 2, 1, 1, 1, 2, 1, 1 }) |app, expected| {
        inline for (.{ proof.report(app), proof.reportWith(app, .{std.testing.io}) }) |findings| {
            var count: usize = 0;
            for (findings) |f| if (f.required) {
                count += 1;
            };
            try expect(count == expected);
        }
    }
}

test "opposite bounds retain their own opaque and known causes after a rejoin" {
    const app = z.program(z.fromValue(@as(u32, 101)), .{
        z.route(.{
            z.when(even, .{ Custom{}, z.filter(z.le(20)) }),
            z.otherwise(.{ ten, z.filter(z.le(30)) }),
        }),
        minimum,
        assert(z.le(25)),
        z.drain(),
    });
    const f = proof.reportWith(app, .{});
    const low = f[f.len - 2];
    const high = f[f.len - 1];
    try expect(low.status == .unknown and low.arm == 0 and low.cause == 3);
    try expect(high.status == .unproven and high.arm == 1 and high.cause == 7);
}

test "a typed report sees the same resource output as a run and never acquires it" {
    const Acquire = struct {
        pub fn acquire(count: *u8) Small {
            count.* += 1;
            return .{};
        }
    };
    const app = z.program(z.fromValue(@as(u32, 1)), .{ Resize{}, assert(z.le(255)), z.drain() });
    const sys = z.system(.{z.system(.{app})});
    var count: u8 = 0;
    const bindings = .{ &count, z.resource(Acquire.acquire, null) };
    const f = proof.reportWith(sys, bindings);
    try expect(f[1].status == .proven and count == 0);
    sys.run(bindings);
    try expect(count == 1);
}

test "layout, validation and measured flow agree on an annotated route" {
    const perf = z.ext.perf;
    const prices = [_]u32{ 9, 10, 100 };
    const app = z.program(z.fromSlice(&prices), .{
        z.route(.{
            z.when(z.ge(100), .{z.map(fits(math.sub(20)))}),
            z.otherwise(.{ten}),
        }),
        minimum,
        z.forEach(support.record(u32)),
    });
    var output: support.Recorder(u32) = .{};
    const deps = .{&output};
    const layout = perf.layout(app, @TypeOf(deps));
    const f = proof.reportWith(app, deps);
    try expect(f.len == 2 and f[0].node == layout.stage("map").node.?);
    try expect(f[1].node == layout.stage("assert").node.?);
    var counts: perf.Report(@TypeOf(app)) = .{};
    const measured = perf.measured(app);
    const measured_deps = deps ++ .{&counts};
    const checked = proof.reportWith(measured, measured_deps);
    try expect(checked.len == 2 and checked[0].status == .proven and checked[1].status == .proven);
    measured.run(measured_deps);
    try output.expect(&.{ 10, 80 });
    try expect(counts.stage("map").pushes == 1 and counts.stage("assert").pushes == 2);
}
