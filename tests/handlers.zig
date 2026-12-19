//! Handler combinators.
const std = @import("std");
const zrx = @import("zrx");
const support = @import("support.zig");

const pipe = zrx.pipe;
const program = zrx.program;
const fromSlice = zrx.fromSlice;
const range = zrx.range;
const map = zrx.map;
const filter = zrx.filter;
const forEach = zrx.forEach;
const not = zrx.not;
const all = zrx.all;
const any = zrx.any;
const compose = zrx.compose;
const orElse = zrx.orElse;
const require = zrx.require;
const reduce = zrx.reduce;
const field = zrx.field;
const fields = zrx.fields;
const constant = zrx.constant;
const inject = zrx.inject;
const collections = zrx.ext.collections;
const itself = collections.itself;
const math = zrx.ext.math;
const eq = zrx.eq;
const ne = zrx.ne;
const lt = zrx.lt;
const le = zrx.le;
const gt = zrx.gt;
const ge = zrx.ge;

const Numbers = support.Recorder(u32);
const record = support.record(u32);

fn isEven(value: u32) bool {
    return value % 2 == 0;
}

const Limit = struct { max: u32 };
fn withinLimit(limit: Limit, value: u32) bool {
    return value <= limit.max;
}

const Calls = struct { count: usize = 0 };
fn counted(calls: *Calls, _: u32) bool {
    calls.count += 1;
    return true;
}

test "comparisons" {
    var seen: Numbers = .{};
    try support.run(program(range(u32, 0, 10), pipe(.{ filter(ge(3)), filter(lt(8)), filter(ne(5)), forEach(record) })), .{&seen});
    try support.run(program(range(u32, 0, 10), pipe(.{ filter(any(.{ eq(0), gt(8) })), forEach(record) })), .{&seen});
    try support.run(program(range(u32, 0, 10), pipe(.{ filter(le(1)), forEach(record) })), .{&seen});
    try seen.expect(&.{ 3, 4, 6, 7, 0, 9, 0, 1 });
}

test "not, all and any forward the dependencies of their predicates" {
    var seen: Numbers = .{};
    const keep = all(.{ not(isEven), withinLimit });
    try support.run(program(range(u32, 0, 10), pipe(.{ filter(keep), forEach(record) })), .{ &seen, Limit{ .max = 6 } });
    try seen.expect(&.{ 1, 3, 5 });
}

test "all and any stop at the first decisive predicate" {
    var seen: Numbers = .{};
    var calls: Calls = .{};
    try support.run(program(range(u32, 0, 4), pipe(.{ filter(all(.{ isEven, counted })), forEach(record) })), .{ &seen, &calls });
    try std.testing.expectEqual(@as(usize, 2), calls.count);
    try support.run(program(range(u32, 0, 4), pipe(.{ filter(any(.{ isEven, counted })), forEach(record) })), .{ &seen, &calls });
    try std.testing.expectEqual(@as(usize, 4), calls.count);
    try seen.expect(&.{ 0, 2, 0, 1, 2, 3 });
}

fn checked(value: u32) error{Seven}!bool {
    if (value == 7) return error.Seven;
    return true;
}

test "a fallible predicate makes the combination fallible" {
    var seen: Numbers = .{};
    const result = support.run(program(range(u32, 5, 10), pipe(.{ filter(all(.{ not(checked), isEven })), forEach(record) })), .{&seen});
    try std.testing.expectError(error.Seven, result);
}

// --- predicates that find a value ---------------------------------------------

/// The half of an even number: an optional, as the condition of `if (x) |found|`.
fn half(value: u32) ?u32 {
    return if (value % 2 == 0) value / 2 else null;
}
fn countedHalf(calls: *Calls, value: u32) ?u32 {
    calls.count += 1;
    return half(value);
}
fn found(halved: anytype) u32 {
    return halved.found;
}

test "all answers what its last predicate finds, once those before it hold" {
    try std.testing.expect(zrx.di.Result("test", all(.{ ge(4), half }), &.{u32}) == ?u32);
    try std.testing.expect(zrx.di.Result("test", all(.{ checked, half }), &.{u32}) == error{Seven}!?u32);
    try std.testing.expect(zrx.di.Result("test", all(.{ ge(4), isEven }), &.{u32}) == bool);

    var seen: Numbers = .{};
    const halves = pipe(.{zrx.route(.{zrx.when(all(.{ ge(4), lt(9), half }), .{ map(found), forEach(record) })})});
    try support.run(program(range(u32, 0, 12), halves), .{&seen});
    try seen.expect(&.{ 2, 3, 4 });
}

test "all does not ask its last predicate once an earlier one does not hold" {
    var seen: Numbers = .{};
    var calls: Calls = .{};
    const halves = pipe(.{zrx.route(.{zrx.when(all(.{ ge(6), countedHalf }), .{ map(found), forEach(record) })})});
    try support.run(program(range(u32, 0, 10), halves), .{ &seen, &calls });
    try seen.expect(&.{ 3, 4 });
    try std.testing.expectEqual(@as(usize, 4), calls.count);
}

test "a predicate of all that fails before the last one fails the run" {
    var seen: Numbers = .{};
    const halves = pipe(.{zrx.route(.{zrx.when(all(.{ checked, half }), .{ map(found), forEach(record) })})});
    try std.testing.expectError(error.Seven, support.run(program(range(u32, 4, 10), halves), .{&seen}));
    try seen.expect(&.{ 2, 3 });
}

test "require gives what its predicate found, or fails with the named error" {
    try std.testing.expect(zrx.di.Result("test", require(half, error.Odd), &.{u32}) == error{Odd}!u32);
    try std.testing.expect(zrx.di.Result("test", require(all(.{ checked, half }), error.Odd), &.{u32}) == error{ Odd, Seven }!u32);

    var seen: Numbers = .{};
    var rejected: Rejected = .{};
    const halves = pipe(.{ zrx.recover(error{Odd}, .{forEach(countOdd)}), map(require(half, error.Odd)), forEach(record) });
    try support.run(program(range(u32, 0, 7), halves), .{ &seen, &rejected });
    try seen.expect(&.{ 0, 1, 2, 3 });
    try std.testing.expectEqual(@as(u32, 3), rejected.odd);
}

test "require takes what all found" {
    var seen: Numbers = .{};
    const result = support.run(program(range(u32, 4, 10), pipe(.{ map(require(all(.{ le(6), half }), error.Rejected)), forEach(record) })), .{&seen});
    try std.testing.expectError(error.Rejected, result);
    try seen.expect(&.{2});
}

const Order = struct { id: u32, price: u32 };
const Tax = struct { percent: u32 };
fn addTax(tax: Tax, price: u32) u32 {
    return price + price * tax.percent / 100;
}
fn nonZero(price: u32) error{Free}!u32 {
    return if (price == 0) error.Free else price;
}

test "field projects, compose chains handlers left to right" {
    var seen: Numbers = .{};
    const orders = [_]Order{ .{ .id = 1, .price = 100 }, .{ .id = 2, .price = 250 } };
    const gross = compose(.{ field(.price), nonZero, addTax });
    try support.run(program(fromSlice(&orders), pipe(.{ map(gross), forEach(record) })), .{ &seen, Tax{ .percent = 20 } });
    try seen.expect(&.{ 120, 300 });

    const free = [_]Order{.{ .id = 3, .price = 0 }};
    try std.testing.expectError(error.Free, support.run(program(fromSlice(&free), pipe(.{ map(gross), forEach(record) })), .{ &seen, Tax{ .percent = 20 } }));
}

const Entry = struct {
    id: u32,
    person: struct { age: u8, contact: struct { ext: ?u16 } },
    @"person.age": u8,
};

const people = [_]Entry{
    .{ .id = 2, .person = .{ .age = 20, .contact = .{ .ext = null } }, .@"person.age" = 81 },
    .{ .id = 3, .person = .{ .age = 31, .contact = .{ .ext = 42 } }, .@"person.age" = 82 },
};

test "field follows a path and keeps literal dotted names distinct" {
    const age = field(.{ .person, .age });
    const steps = zrx.meta.facts(age).steps;
    try std.testing.expect(steps.len == 2 and steps[0] == field(.person) and steps[1] == field(.age));
    var seen: support.Recorder(u8) = .{};
    const recordAge = forEach(support.record(u8));
    program(fromSlice(&people), .{ map(age), recordAge }).run(.{&seen});
    program(fromSlice(&people), .{ map(field(.@"person.age")), recordAge }).run(.{&seen});
    const sumAges = compose(.{ .{ itself, age }, math.sum });
    program(fromSlice(&people), .{ zrx.fold(0, sumAges), recordAge }).run(.{&seen});
    try seen.expect(&.{ 20, 31, 81, 82, 51 });
}

test "fields returns one ordered tuple of several types and preserves optional leaves" {
    const Row = struct { ?u16, u32, u8 };
    const project = fields(.{ .{ .person, .contact, .ext }, .id, .{ .person, .age } });
    var seen: support.Recorder(Row) = .{};
    program(fromSlice(&people), .{ map(project), forEach(support.record(Row)) }).run(.{&seen});
    try seen.expect(&.{ .{ null, 2, 20 }, .{ 42, 3, 31 } });
}

test "fields preserves borrowed values and repeated paths" {
    const Row = struct { id: u32, person: struct { name: []const u8 } };
    const row: Row = .{ .id = 42, .person = .{ .name = "Ada" } };
    const label = .{ .person, .name };
    const project = fields(.{ label, .id, label });
    const tuple = zrx.di.invoke(project, .{}, .{&row});
    try std.testing.expect(tuple[0].ptr == row.person.name.ptr);
    try std.testing.expectEqual(row.id, tuple[1]);
    try std.testing.expect(tuple[2].ptr == tuple[0].ptr);
}

test "fields reads one record, then an explicit argument group consumes the tuple" {
    const F = struct {
        fn score(id: u32, age: u8) u32 {
            return id * age;
        }
    };
    const score = compose(.{ fields(.{ .id, .{ .person, .age } }), .{ itself, itself }, F.score });
    var seen: Numbers = .{};
    program(fromSlice(&people), .{ map(score), forEach(record) }).run(.{&seen});
    try seen.expect(&.{ 40, 93 });
}

test "field paths and fields propagate the first error in selector order" {
    const Profile = struct { age: u8 };
    const Input = struct { id: error{NoId}!u32, profile: error{NoProfile}!Profile };
    const row: Input = .{ .id = error.NoId, .profile = error.NoProfile };
    const path = .{ .profile, .age };
    const project = fields(.{ .id, path });
    const R = zrx.di.Result("test", project, &.{Input});
    try std.testing.expect(R == error{ NoId, NoProfile }!struct { u32, u8 });
    try std.testing.expectError(error.NoId, zrx.di.invoke(project, .{}, .{row}));
    try std.testing.expectError(error.NoProfile, zrx.di.invoke(fields(.{ path, .id }), .{}, .{row}));
    const good: Input = .{ .id = 5, .profile = .{ .age = 9 } };
    try std.testing.expectEqualDeep(@as(struct { u32, u8 }, .{ 5, 9 }), try zrx.di.invoke(project, .{}, .{good}));
}

test "composed predicates work on projections" {
    var seen: Numbers = .{};
    const orders = [_]Order{ .{ .id = 1, .price = 100 }, .{ .id = 2, .price = 250 }, .{ .id = 3, .price = 90 } };
    const expensive = compose(.{ field(.price), ge(100) });
    try support.run(program(fromSlice(&orders), pipe(.{ filter(expensive), map(field(.id)), forEach(record) })), .{&seen});
    try seen.expect(&.{ 1, 2 });
}

const Fallback = struct { value: u32 };
fn positive(price: u32) error{ Free, TooHigh }!u32 {
    if (price == 0) return error.Free;
    if (price > 1000) return error.TooHigh;
    return price;
}
fn substitute(fallback: Fallback, err: error{ Free, TooHigh }, price: u32) u32 {
    return switch (err) {
        error.Free => fallback.value,
        error.TooHigh => price / 10,
    };
}
fn giveUp(err: anyerror, _: u32) error{GaveUp}!u32 {
    return if (err == error.TooHigh) error.GaveUp else 1;
}

test "orElse turns a failure into a value, with the error and the item" {
    var seen: Numbers = .{};
    const prices = [_]u32{ 5, 0, 5000 };
    try support.run(program(fromSlice(&prices), pipe(.{ map(orElse(positive, substitute)), forEach(record) })), .{ &seen, Fallback{ .value = 99 } });
    try seen.expect(&.{ 5, 99, 500 });
}

test "orElse forwards a reducer's original state and item after the error" {
    const Sum = struct {
        fn add(limit: Limit, state: u64, value: u32) error{Large}!u64 {
            if (value > limit.max) return error.Large;
            return state + value;
        }

        fn cap(limit: Limit, err: anytype, state: u64, value: u32) u64 {
            return switch (err) {
                error.Large => state + @min(value, limit.max),
            };
        }
    };
    var seen: support.Recorder(u64) = .{};
    const work = zrx.fold(@as(u64, 10), orElse(Sum.add, Sum.cap));
    program(range(u32, 1, 5), .{ work, forEach(support.record(u64)) }).run(.{ Limit{ .max = 2 }, &seen });
    try seen.expect(&.{17});
}

test "orElse works on composed handlers and may itself fail" {
    var seen: Numbers = .{};
    const orders = [_]Order{ .{ .id = 1, .price = 0 }, .{ .id = 2, .price = 7 }, .{ .id = 3, .price = 5000 } };
    const price = orElse(compose(.{ field(.price), positive }), orderFallback);
    const result = support.run(program(fromSlice(&orders), pipe(.{ map(price), forEach(record) })), .{&seen});
    try std.testing.expectError(error.GaveUp, result);
    try seen.expect(&.{ 1, 7 });
}
fn orderFallback(err: anyerror, order: Order) error{GaveUp}!u32 {
    return giveUp(err, order.price);
}

var fallbacks: u32 = 0;
fn interrupted(value: u32) error{ Canceled, Odd }!u32 {
    if (value == 2) return error.Canceled;
    if (value % 2 == 1) return error.Odd;
    return value;
}
fn countFallback(_: error{ Canceled, Odd }, _: u32) u32 {
    fallbacks += 1;
    return 0;
}

test "orElse falls back from failures but never from a cancellation" {
    var seen: Numbers = .{};
    fallbacks = 0;
    const result = support.run(program(range(u32, 0, 5), pipe(.{ map(orElse(interrupted, countFallback)), forEach(record) })), .{&seen});
    try std.testing.expectError(error.Canceled, result);
    try seen.expect(&.{ 0, 0 });
    try std.testing.expectEqual(@as(u32, 1), fallbacks);
}

fn narrowFallback(_: error{Odd}, _: u32) u32 {
    fallbacks += 1;
    return 0;
}

test "a fallback need not name Canceled, which it is never given" {
    var seen: Numbers = .{};
    fallbacks = 0;
    const result = support.run(program(range(u32, 0, 5), pipe(.{ map(orElse(interrupted, narrowFallback)), forEach(record) })), .{&seen});
    try std.testing.expectError(error.Canceled, result);
    try seen.expect(&.{ 0, 0 });
    try std.testing.expectEqual(@as(u32, 1), fallbacks);
}

// --- require --------------------------------------------------------------

test "require passes the item on, or fails with the named error" {
    var seen: Numbers = .{};
    const values = [_]u32{ 5, 4, 2, 9 };
    const result = support.run(program(fromSlice(&values), pipe(.{ map(require(ge(3), error.TooSmall)), forEach(record) })), .{&seen});
    try std.testing.expectError(error.TooSmall, result);
    try seen.expect(&.{ 5, 4 });
}

test "require returns the item it was given, not what the predicate looked at" {
    var seen: Numbers = .{};
    const orders = [_]Order{ .{ .id = 1, .price = 100 }, .{ .id = 2, .price = 250 }, .{ .id = 3, .price = 9000 } };
    const affordable = require(compose(.{ field(.price), all(.{ ge(100), le(1000) }) }), error.OutOfRange);
    const result = support.run(program(fromSlice(&orders), pipe(.{ map(affordable), map(field(.id)), forEach(record) })), .{&seen});
    try std.testing.expectError(error.OutOfRange, result);
    try seen.expect(&.{ 1, 2 });
}

test "require forwards the predicate's dependencies" {
    var seen: Numbers = .{};
    const limited = program(range(u32, 0, 10), pipe(.{ map(require(withinLimit, error.OverLimit)), forEach(record) }));
    try std.testing.expectError(error.OverLimit, support.run(limited, .{ &seen, Limit{ .max = 2 } }));
    try seen.expect(&.{ 0, 1, 2 });
}

test "require fails with the predicate's own error when the predicate fails" {
    const Checked = zrx.di.Result("test", require(checked, error.Rejected), &.{u32});
    try std.testing.expect(Checked == error{ Rejected, Seven }!u32);
    try std.testing.expect(zrx.di.Result("test", require(isEven, error.Odd), &.{u32}) == error{Odd}!u32);

    var seen: Numbers = .{};
    const result = support.run(program(range(u32, 5, 10), pipe(.{ map(require(checked, error.Rejected)), forEach(record) })), .{&seen});
    try std.testing.expectError(error.Seven, result);
    try seen.expect(&.{ 5, 6 });
}

fn priceOrZero(_: error{ Free, Cheap }, _: Order) u32 {
    return 0;
}

test "require works inside compose and under orElse" {
    var seen: Numbers = .{};
    const orders = [_]Order{ .{ .id = 1, .price = 100 }, .{ .id = 2, .price = 0 }, .{ .id = 3, .price = 50 }, .{ .id = 4, .price = 300 } };
    const gross = compose(.{ field(.price), nonZero, require(ge(100), error.Cheap), addTax });
    try support.run(program(fromSlice(&orders), pipe(.{ map(orElse(gross, priceOrZero)), forEach(record) })), .{ &seen, Tax{ .percent = 10 } });
    try seen.expect(&.{ 110, 0, 0, 330 });
}

const Rejected = struct { odd: u32 = 0 };
fn countOdd(rejected: *Rejected, _: zrx.Failed(error{Odd}, u32)) void {
    rejected.odd += 1;
}

test "an item that require fails can be skipped with recover" {
    var seen: Numbers = .{};
    var rejected: Rejected = .{};
    const evens = pipe(.{ zrx.recover(error{Odd}, .{forEach(countOdd)}), map(require(isEven, error.Odd)), forEach(record) });
    try support.run(program(range(u32, 0, 5), evens), .{ &seen, &rejected });
    try seen.expect(&.{ 0, 2, 4 });
    try std.testing.expectEqual(@as(u32, 2), rejected.odd);
}

test "constant replaces every item" {
    var seen: Numbers = .{};
    try support.run(program(range(u32, 0, 3), pipe(.{ map(constant(@as(u32, 9))), forEach(record) })), .{&seen});
    try seen.expect(&.{ 9, 9, 9 });
}

// --- argument groups in compose -------------------------------------------

const orders_by_id = [_]Order{
    .{ .id = 1, .price = 10 },
    .{ .id = 2, .price = 20 },
    .{ .id = 1, .price = 5 },
};
const orderTotal = compose(.{ .{ itself, field(.price) }, math.sum });

test "the same composed reducer infers the state in fold, scan, reduce and foldBy" {
    var seen: Numbers = .{};
    const source = fromSlice(&orders_by_id);
    program(source, .{ zrx.fold(0, orderTotal), forEach(record) }).run(.{&seen});
    program(source, .{ zrx.scan(0, orderTotal), forEach(record) }).run(.{&seen});
    program(zrx.fromValue(orders_by_id), .{ map(reduce(0, orderTotal)), forEach(record) }).run(.{&seen});
    program(source, .{ zrx.batch(2), map(reduce(0, orderTotal)), forEach(record) }).run(.{&seen});
    try support.run(program(source, .{
        collections.foldBy(2, field(.id), 0, orderTotal),
        map(field(.item)),
        forEach(record),
    }), .{&seen});
    try seen.expect(&.{ 35, 10, 30, 35, 35, 30, 5, 15, 20 });
}

test "the projected type, the consumer's State and an explicit seed can all differ" {
    const values = [_]Order{ .{ .id = 1, .price = std.math.maxInt(u32) }, .{ .id = 2, .price = 1 } };
    const total = compose(.{ .{ itself, field(.price) }, math.checked.sum });
    const narrow = zrx.di.invoke(reduce(0, total), .{}, .{values});
    try std.testing.expect(@TypeOf(narrow) == error{Overflow}!u32);
    try std.testing.expectError(error.Overflow, narrow);
    const wide = zrx.di.invoke(reduce(@as(u64, 0), total), .{}, .{values});
    try std.testing.expectEqual(@as(u64, 1 << 32), try wide);
    const count = compose(.{ .{ itself, field(.price) }, math.count });
    const n = zrx.di.invoke(reduce(0, count), .{}, .{values});
    try std.testing.expect(@TypeOf(n) == usize and n == 2);
    const Reading = struct { price: f32 };
    const empty = zrx.di.invoke(reduce(0.5, orderTotal), .{}, .{[_]Reading{}});
    try std.testing.expect(@TypeOf(empty) == f32 and empty == 0.5);
    const nested = compose(.{ .{ itself, field(.order) }, orderTotal });
    const Wrapped = struct { order: Order };
    try std.testing.expectEqual(10, zrx.di.invoke(reduce(0, nested), .{}, .{[_]Wrapped{.{ .order = orders_by_id[0] }}}));
    const minimum = compose(.{ .{ itself, field(.price) }, math.min });
    try std.testing.expectEqual(@as(?u32, 5), zrx.di.invoke(reduce(@as(?u32, null), minimum), .{}, .{orders_by_id}));
}

test "a typed state projection takes precedence and an opaque reducer can take a typed seed" {
    const F = struct {
        fn widen(n: u32) u64 {
            return n;
        }
        fn narrow(n: u64) u32 {
            return @intCast(n);
        }
        fn generic(state: anytype, n: u32) @TypeOf(state) {
            return state + n;
        }
    };
    const changed = compose(.{ .{ F.widen, field(.price) }, math.sum, F.narrow });
    const result = zrx.di.invoke(reduce(0, changed), .{}, .{orders_by_id});
    try std.testing.expect(@TypeOf(result) == u32 and result == 35);
    const generic = compose(.{ .{ itself, field(.price) }, F.generic });
    try std.testing.expectEqual(35, zrx.di.invoke(reduce(@as(u64, 0), generic), .{}, .{orders_by_id}));
}

fn cappedTotal(scale: Scale, limit: Limit, state: u64, price: u32) u64 {
    return state + @min(limit.max, scale.by * price);
}

test "constant fixes just its position and inject gets the next dependency by type" {
    const scale = Scale{ .by = 2 };
    const limit = Limit{ .max = 25 };
    const implicit = compose(.{ .{ itself, field(.price) }, cappedTotal });
    const fixed_limit = compose(.{ .{ constant(limit), itself, field(.price) }, cappedTotal });
    const fixed_scale = compose(.{ .{ constant(scale), inject, itself, field(.price) }, cappedTotal });
    const needs = comptime zrx.di.signature("test", fixed_scale, 2).needs;
    try std.testing.expect(needs.len == 1 and needs[0] == Limit);
    var seen: support.Recorder(u64) = .{};
    inline for (.{ implicit, fixed_limit, fixed_scale }, .{ .{ limit, scale }, .{scale}, .{limit} }) |reducer, deps| {
        program(fromSlice(&orders_by_id), .{ zrx.fold(0, reducer), forEach(support.record(u64)) }).run(deps ++ .{&seen});
    }
    try seen.expect(&.{ 55, 55, 55 });
    const sequential = compose(.{ cappedTotal, math.add(1) });
    try std.testing.expectEqual(47, zrx.di.invoke(reduce(0, sequential), .{ scale, limit }, .{[_]u32{ 10, 20 }}));
}

test "implicit, explicit and projected dependencies share storage but keep their positions" {
    const F = struct {
        fn price(s: Scale, value: u32) u32 {
            return s.by * value;
        }
        fn combine(a: Scale, b: Scale, c: Scale, d: Scale, value: u32) u32 {
            return a.by * 1000 + b.by * 100 + c.by * 10 + d.by + value;
        }
    };
    const h = compose(.{ .{ constant(Scale{ .by = 5 }), inject, inject, F.price }, F.combine });
    const Bound = zrx.di.Bound("test", h, struct { Scale, Limit }, &.{u32});
    try std.testing.expectEqual(@sizeOf(Scale), @sizeOf(Bound));
    const bound = Bound.init(.{ .{ .by = 2 }, .{ .max = 0 } });
    try std.testing.expectEqual(2528, bound.call(.{3}));
}

test "injection after the state uses the run binding even when all arguments have the same type" {
    const F = struct {
        fn award(rate: u64, state: u64, cap: u64, amount: u64) u64 {
            return state + @min(cap, rate * amount);
        }
    };
    const points = compose(.{ .{ constant(3), itself, inject, itself }, F.award });
    const app = program(fromSlice(&[_]u64{ 2, 5 }), .{
        zrx.fold(0, points),
        forEach(support.record(u64)),
    }).provide(.{@as(u64, 10)});
    var seen: support.Recorder(u64) = .{};
    app.run(.{&seen});
    app.run(.{ &seen, @as(u64, 4) });
    try seen.expect(&.{ 16, 8 });
}

test "a tuple stays one value until an explicit group consumes its fields" {
    const F = struct {
        const Pair = struct { u32, u32 };
        fn split(n: u32) Pair {
            return .{ n, n + 1 };
        }
        fn one(pair: Pair) u32 {
            return pair[0] * pair[1];
        }
        fn together(by: u32, pair: Pair) Pair {
            return .{ by * pair[0], by * pair[1] };
        }
        fn join(a: u32, b: u32) Pair {
            return .{ a + b, b };
        }
    };
    const scalar = compose(.{ F.split, F.one });
    const groups = compose(.{
        F.split,
        .{ constant(2), itself },
        F.together,
        .{ math.add(1), itself },
        F.join,
        .{ itself, math.mul(2) },
        sum,
        math.sub(1),
    });
    var seen: Numbers = .{};
    program(zrx.fromValue(@as(u32, 3)), .{ map(scalar), forEach(record) }).run(.{&seen});
    program(zrx.fromValue(@as(u32, 3)), .{ map(groups), forEach(record) }).run(.{&seen});
    try seen.expect(&.{ 12, 30 });
}

test "three arguments with a nested tuple, its own typed injection and constant" {
    const F = struct {
        fn combine(a: u32, b: struct { u32, Limit, u32 }, c: u32) u32 {
            return a + @min(b[0] * b[2], b[1].max) + c;
        }
    };
    const h = compose(.{ .{ itself, .{ itself, inject, constant(3) }, itself }, F.combine });
    const tuple: struct { u32, u32, u32 } = .{ 1, 5, 2 };
    const env = .{Limit{ .max = 12 }};
    try std.testing.expectEqual(15, zrx.di.invoke(h, env, tuple));
    try std.testing.expectEqual(15, zrx.di.invoke(h, env, .{tuple}));
}

test "a nested group projects a tuple to one argument in a wider group" {
    const F = struct {
        fn join(a: u32, b: u32, c: u32, d: u32, e: u32, f: u32, g: u32, pair: struct { u32, u32 }) u32 {
            return a + b + c + d + e + f + g + pair[0] * 10 + pair[1];
        }
    };
    const h = compose(.{
        .{ itself, itself, itself, itself, itself, itself, itself, .{ math.mul(2), math.sub(1) } },
        F.join,
    });
    const tuple: struct { u32, u32, u32, u32, u32, u32, u32, struct { u32, u32 } } =
        .{ 1, 2, 3, 4, 5, 6, 7, .{ 8, 9 } };
    try std.testing.expectEqual(196, zrx.di.invoke(h, .{}, .{tuple}));
}

test "projection errors stop the group left to right and preserve every error set" {
    const F = struct {
        fn visit(calls: *Calls, n: u32) error{Zero}!u32 {
            calls.count = calls.count * 10 + n;
            return if (n == 0) error.Zero else n;
        }
        fn join(calls: *Calls, a: u32, b: u32, c: u32) error{Large}!u32 {
            calls.count = calls.count * 10 + 9;
            return if (c > 3) error.Large else a + b + c;
        }
    };
    const h = compose(.{ .{ F.visit, F.visit, F.visit }, F.join, nonZero });
    const Triple = struct { u32, u32, u32 };
    try std.testing.expect(zrx.di.Result("test", h, &.{Triple}) == error{ Zero, Large, Free }!u32);
    var calls: Calls = .{};
    try std.testing.expectError(error.Zero, zrx.di.invoke(h, .{&calls}, .{Triple{ 1, 0, 3 }}));
    try std.testing.expectEqual(10, calls.count);
    calls.count = 0;
    try std.testing.expectError(error.Large, zrx.di.invoke(h, .{&calls}, .{Triple{ 1, 2, 4 }}));
    try std.testing.expectEqual(1249, calls.count);
    calls.count = 0;
    try std.testing.expectEqual(6, try zrx.di.invoke(h, .{&calls}, .{Triple{ 1, 2, 3 }}));
    try std.testing.expectEqual(1239, calls.count);
}

test "a fallible projection contributes its payload to inference and its errors to the run" {
    const F = struct {
        fn widen(calls: *Calls, price: u32) error{Free}!u64 {
            calls.count += 1;
            return try nonZero(price);
        }
    };
    var calls: Calls = .{};
    const total = compose(.{ .{ itself, compose(.{ field(.price), F.widen }) }, math.checked.sum });
    const result = zrx.di.invoke(reduce(0, total), .{&calls}, .{orders_by_id});
    try std.testing.expect(@TypeOf(result) == error{ Overflow, Free }!u64);
    try std.testing.expectEqual(35, try result);
    try std.testing.expectEqual(3, calls.count);
    const source = zrx.fromValue(Order{ .id = 0, .price = 0 });
    try std.testing.expectError(error.Free, support.run(program(source, .{ zrx.fold(0, total), zrx.drain() }), .{&calls}));
    try std.testing.expectEqual(4, calls.count);
}

test "a grouped fallback receives the error, state and item, and cancellation passes" {
    const F = struct {
        fn step(state: u32, order: Order) error{ Canceled, Odd }!u32 {
            return state + try interrupted(order.id);
        }
        fn substitutePrice(_: error{ Canceled, Odd }, state: u32, price: u32) u32 {
            return state + price;
        }
    };
    const fallback = compose(.{ .{ itself, itself, field(.price) }, F.substitutePrice });
    const step = orElse(F.step, fallback);
    var seen: Numbers = .{};
    const app = program(fromSlice(&orders_by_id), .{ zrx.scan(@as(u32, 0), step), forEach(record) });
    try std.testing.expectError(error.Canceled, support.run(app, .{&seen}));
    try seen.expect(&.{10});
}

test "a comparator can project both items before calling a function" {
    const F = struct {
        fn less(a: u32, b: u32) bool {
            return a < b;
        }
    };
    const before = compose(.{ .{ field(.price), field(.price) }, F.less });
    var seen: Numbers = .{};
    try support.run(program(fromSlice(&orders_by_id), .{
        collections.sorted(3, before), map(field(.price)), forEach(record),
    }), .{&seen});
    try seen.expect(&.{ 5, 10, 20 });
}

test "a type constant specializes a standard parser and preserves its errors" {
    const decimal = compose(.{ .{ constant(u32), itself, constant(10) }, std.fmt.parseInt });
    const small = compose(.{ .{ constant(u8), itself, constant(10) }, std.fmt.parseInt });
    const texts = [_][]const u8{ "12", "256" };
    var seen: Numbers = .{};
    try support.run(program(fromSlice(&texts), .{ map(decimal), forEach(record) }), .{&seen});
    try seen.expect(&.{ 12, 256 });
    try std.testing.expectError(error.Overflow, zrx.di.invoke(small, .{}, .{texts[1]}));
    try std.testing.expectError(error.InvalidCharacter, zrx.di.invoke(decimal, .{}, .{@as([]const u8, "bad")}));
    try std.testing.expectEqual(0, @sizeOf(zrx.di.Bound("test", decimal, @TypeOf(.{}), &.{[]const u8})));
}

test "a type argument can precede dependent data, including a tuple and a typed literal" {
    const quotient = compose(.{ .{ constant(i32), itself, itself }, std.math.divFloor });
    const pair: struct { i32, i32 } = .{ -5, 2 };
    try std.testing.expectEqual(-3, try zrx.di.invoke(quotient, .{}, .{pair}));
    try std.testing.expectError(error.DivisionByZero, zrx.di.invoke(quotient, .{}, .{ @as(i32, 2), @as(i32, 0) }));
    const plus = compose(.{ .{ constant(u8), itself, constant(@as(u8, 2)) }, std.math.add });
    try std.testing.expectError(error.Overflow, zrx.di.invoke(plus, .{}, .{@as(u8, 255)}));
    const narrow = compose(.{ .{ constant(u8), itself }, std.math.cast });
    try std.testing.expectEqual(@as(?u8, null), zrx.di.invoke(narrow, .{}, .{@as(u32, 256)}));
}

test "type slots keep repeated leading dependencies, injected slots and reducer state in position" {
    const F = struct {
        fn apply(a: Scale, b: Scale, total: u64, comptime T: type, limit: Limit, item: T, comptime U: type) U {
            return total + @min(limit.max, a.by * item + b.by);
        }
    };
    const total = compose(.{ .{ itself, constant(u32), inject, field(.price), constant(u64) }, F.apply });
    const Env = struct { Scale, Limit };
    const Bound = zrx.di.Bound("test", total, Env, &.{ u64, Order });
    try std.testing.expectEqual(@sizeOf(Env), @sizeOf(Bound));
    var seen: support.Recorder(u64) = .{};
    program(fromSlice(&orders_by_id), .{ zrx.fold(0, total), forEach(support.record(u64)) }).run(.{
        Limit{ .max = 25 }, Scale{ .by = 2 }, &seen,
    });
    try seen.expect(&.{59});
}

test "standard math functions work directly and on grouped inputs" {
    var seen: support.Recorder(f64) = .{};
    const values = [_]f64{ 9, -1, 16 };
    program(fromSlice(&values), .{
        map(std.math.sqrt),
        filter(std.math.isFinite),
        zrx.fold(@as(f64, 0), std.math.hypot),
        forEach(support.record(f64)),
    }).run(.{&seen});
    const pair: struct { f64, f64 } = .{ 3, 4 };
    const distance = compose(.{ .{ itself, itself }, std.math.hypot });
    program(zrx.fromValue(pair), .{ map(distance), forEach(support.record(f64)) }).run(.{&seen});
    try seen.expect(&.{ 5, 5 });
}

// --- reduce ---------------------------------------------------------------

fn sum(total: u32, value: u32) u32 {
    return total + value;
}

const Scale = struct { by: u32 };
fn scaledSum(scale: Scale, total: u32, value: u32) u32 {
    return total + value * scale.by;
}

fn sumBelowTen(total: u32, value: u32) error{TooLarge}!u32 {
    if (value >= 10) return error.TooLarge;
    return total + value;
}

test "reduce folds the elements of an array, slice or batch item" {
    var seen: Numbers = .{};
    const rows = [_][3]u32{ .{ 1, 2, 3 }, .{ 10, 20, 30 } };
    try support.run(program(fromSlice(&rows), .{ map(reduce(0, sum)), forEach(record) }), .{&seen});

    const slices = [_][]const u32{ &.{ 4, 5 }, &.{}, &.{6} };
    try support.run(program(fromSlice(&slices), .{ map(reduce(100, sum)), forEach(record) }), .{&seen});

    // The last batch is partial: only its valid items are folded.
    try support.run(program(range(u32, 1, 6), .{ zrx.batch(2), map(reduce(0, sum)), forEach(record) }), .{&seen});
    try seen.expect(&.{ 6, 60, 109, 100, 106, 3, 7, 5 });
}

test "reduce forwards the reducer's dependencies and its errors" {
    var seen: Numbers = .{};
    const rows = [_][2]u32{ .{ 1, 2 }, .{ 3, 4 } };
    try support.run(program(fromSlice(&rows), .{ map(reduce(0, scaledSum)), forEach(record) }), .{ &seen, Scale{ .by = 10 } });
    try seen.expect(&.{ 30, 70 });

    const mixed = [_][2]u32{ .{ 1, 2 }, .{ 3, 40 } };
    const failing = program(fromSlice(&mixed), .{ map(reduce(0, sumBelowTen)), forEach(record) });
    try std.testing.expectError(error.TooLarge, support.run(failing, .{&seen}));
    try seen.expect(&.{ 30, 70, 3 });
}

const Spread = struct {
    low: u32 = std.math.maxInt(u32),
    high: u32 = 0,

    fn add(spread: Spread, value: u32) Spread {
        return .{ .low = @min(spread.low, value), .high = @max(spread.high, value) };
    }

    fn width(spread: Spread) u32 {
        return spread.high - spread.low;
    }
};

test "reduce composes: a struct seed, then a handler over the result" {
    var seen: Numbers = .{};
    const rows = [_][3]u32{ .{ 5, 1, 9 }, .{ 7, 7, 7 } };
    try support.run(program(fromSlice(&rows), .{ map(compose(.{ reduce(Spread{}, Spread.add), Spread.width })), forEach(record) }), .{&seen});
    try seen.expect(&.{ 8, 0 });
}

test "orElse with anyerror keeps only cancellation when the fallback is infallible" {
    const Wide = struct {
        fn check(item: u32) anyerror!u32 {
            return interrupted(item);
        }

        fn fallback(_: anyerror, _: u32) u32 {
            return 42;
        }
    };
    var seen: Numbers = .{};
    const work = program(range(u32, 0, 5), .{ map(orElse(Wide.check, Wide.fallback)), forEach(record) });
    const left = support.runLeft(work, .{&seen});
    try std.testing.expectEqualStrings("Canceled ", left.names());
    try std.testing.expectEqual(error.Canceled, left.err.?);
    try seen.expect(&.{ 0, 42 });
}

test "reduce consumes a copy of an iterator and propagates reader and reducer errors" {
    const Cursor = struct {
        value: u32,

        pub fn next(self: *@This()) error{Read}!?u32 {
            if (self.value == 0) return null;
            if (self.value == 5) return error.Read;
            self.value -= 1;
            return self.value;
        }
    };
    const rows = [_]Cursor{ .{ .value = 3 }, .{ .value = 0 }, .{ .value = 5 } };
    var seen: Numbers = .{};
    const work = program(fromSlice(&rows), .{ map(reduce(1, scaledSum)), forEach(record) });
    try std.testing.expectError(error.Read, support.run(work, .{ Scale{ .by = 2 }, &seen }));
    try seen.expect(&.{ 7, 1 });
    const failing = program(zrx.fromValue(Cursor{ .value = 12 }), .{ map(reduce(0, sumBelowTen)), forEach(record) });
    const left = support.runLeft(failing, .{&seen});
    try std.testing.expectEqualStrings("Read TooLarge ", left.names());
    try std.testing.expectEqual(error.TooLarge, left.err.?);
}

test "reduce folds the values of a query iterator" {
    const Query = zrx.ext.http.Request.Query;
    const Reducer = struct {
        fn add(total: u32, pair: zrx.ext.http.Request.Pair) u32 {
            return total + (std.fmt.parseInt(u32, pair.value, 10) catch 0);
        }
        fn decimal(value: []const u8) std.fmt.ParseIntError!u32 {
            return std.fmt.parseInt(u32, value, 10);
        }
    };
    const query: Query = .{ .pairs = std.mem.splitScalar(u8, "x=3&&y=5", '&') };
    var seen: Numbers = .{};
    program(zrx.fromValue(query), .{ map(reduce(0, Reducer.add)), forEach(record) }).run(.{&seen});
    const amount = compose(.{ field(.value), orElse(Reducer.decimal, constant(@as(u32, 0))) });
    const total = compose(.{ .{ itself, amount }, math.sum });
    program(zrx.fromValue(query), .{ map(reduce(0, total)), forEach(record) }).run(.{&seen});
    try seen.expect(&.{ 8, 8 });
}
