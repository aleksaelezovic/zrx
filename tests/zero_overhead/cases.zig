//! Zero-overhead fixtures.
//!
//! Every case is written twice: as a zrx program and as the loop one would
//! write by hand. The build compiles this file once per variant in ReleaseFast
//! and `tools/same_code.zig` compares the optimized code of each exported
//! function: `same_*` must be the same instructions, `lean_*` must be free of
//! calls and extra memory traffic. `behavior.zig` runs both variants of every
//! case and requires equal results.
const std = @import("std");
const zrx = @import("zrx");

const pipe = zrx.pipe;
const program = zrx.program;
const fromSlice = zrx.fromSlice;
const map = zrx.map;
const filter = zrx.filter;
const tap = zrx.tap;
const fold = zrx.fold;
const take = zrx.take;
const flatten = zrx.flatten;
const recover = zrx.recover;
const branch = zrx.branch;
const route = zrx.route;
const when = zrx.when;
const otherwise = zrx.otherwise;
const forEach = zrx.forEach;
const drain = zrx.drain;

comptime {
    // An error is given its number when the compiler first meets it, and the
    // two variants do not meet them in the same order. The optimizer picks
    // between equivalent forms by such constants, so they are met here, in
    // one order for both.
    for (.{ error.TooSmall, error.Zero, error.TooLarge, error.TooManyItems, error.TooManyKeys }) |err| _ = @intFromError(err);
}

/// Which variant the exported functions are compiled as.
const exported_with_zrx = @import("variant").with_zrx;

const Scale = struct { by: u32 };
const Result = struct { out: *u64 };
const Second = struct { out: *u64 };

fn scale(factor: Scale, value: u32) u32 {
    return value *% factor.by;
}
fn isLarge(value: u32) bool {
    return value >= 6;
}
fn isEven(value: u32) bool {
    return value % 2 == 0;
}
fn add(sum: u64, value: u32) u64 {
    return sum +% value;
}
fn store(result: Result, value: u64) void {
    result.out.* = value;
}
fn storeSecond(result: Second, value: u64) void {
    result.out.* = value;
}

/// A run returns nothing. For a program that cannot fail that is all there
/// is to it: with anything left to fail with, this would not compile.
fn run(runnable: anytype, deps: anytype) void {
    runnable.run(deps);
}

/// Where a fixture that can fail says so: a flag its rescue sets, as the
/// hand-written loop sets it where it fails.
const Outcome = struct { failed: *bool };

fn noteFailed(outcome: Outcome, _: anyerror) void {
    outcome.failed.* = true;
}

/// Runs a program that can fail and says whether it came to its end.
fn ran(runnable: anytype, deps: anytype) bool {
    var failed = false;
    runnable.run(deps ++ .{ Outcome{ .failed = &failed }, zrx.rescue(noteFailed) });
    return !failed;
}

// The hand loop publishes the same counters as the measured program.
// Only local integers change while the items flow.
const perf = zrx.ext.perf;
fn countedApp(items: []const u32) @TypeOf(program(fromSlice(items), .{ filter(isEven), drain() })) {
    return program(fromSlice(items), .{ filter(isEven), drain() });
}
const Counts = perf.Report(@TypeOf(countedApp(&.{})));

pub fn countedFlow(comptime with_zrx: bool, items: []const u32, out: *[2]usize) void {
    var report: Counts = .{};
    if (with_zrx) {
        perf.measured(countedApp(items)).run(.{&report});
    } else {
        inline for (&report.samples) |*s| _ = @atomicRmw(usize, &s.started, .Add, 1, .monotonic);
        var kept: usize = 0;
        for (items) |v| kept +%= @intFromBool(isEven(v));
        inline for (&report.samples, .{ items.len, kept }) |*s, n| {
            _ = @atomicRmw(usize, &s.pushes, .Add, n, .monotonic);
            _ = @atomicRmw(usize, &s.finished, .Add, 1, .monotonic);
        }
    }
    out.* = .{ report.samples[0].pushes, report.samples[1].pushes };
}

export fn same_counted(ptr: [*]const u32, len: usize, out: *[2]usize) void {
    countedFlow(exported_with_zrx, ptr[0..len], out);
}

// --- per-item bindings -----------------------------------------------------

fn scaleOf(value: u32) struct { Scale } {
    return .{.{ .by = value }};
}

pub fn scoped(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        run(program(fromSlice(items), .{
            zrx.using(scaleOf, .{map(scale)}),
            fold(0, add),
            forEach(store),
        }), .{Result{ .out = out }});
    } else {
        var total: u64 = 0;
        for (items) |value| total +%= value *% value;
        out.* = total;
    }
}

export fn same_using(ptr: [*]const u32, len: usize, out: *u64) void {
    scoped(exported_with_zrx, ptr[0..len], out);
}

pub fn claims(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const proof = zrx.ext.proof;
        run(program(fromSlice(items), .{
            filter(zrx.ge(30)),
            map(proof.fits(zrx.ext.math.sub(20))),
            proof.assert(zrx.ge(10)),
            fold(@as(u64, 0), add),
            forEach(store),
        }), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (items) |n| {
            if (n >= 30) sum +%= n - 20;
        }
        out.* = sum;
    }
}

export fn same_proof(ptr: [*]const u32, len: usize, out: *u64) void {
    claims(exported_with_zrx, ptr[0..len], out);
}

// --- injected map, filter, fold ---------------------------------------------

pub fn sumScaled(comptime with_zrx: bool, items: []const u32, by: u32, out: *u64) void {
    if (with_zrx) {
        run(program(fromSlice(items), .{ map(scale), filter(isLarge), fold(@as(u64, 0), add), forEach(store) }), .{ Scale{ .by = by }, Result{ .out = out } });
    } else {
        var sum: u64 = 0;
        for (items) |value| {
            const scaled = value *% by;
            if (scaled >= 6) sum +%= scaled;
        }
        out.* = sum;
    }
}

export fn same_sum_scaled(ptr: [*]const u32, len: usize, by: u32, out: *u64) void {
    sumScaled(exported_with_zrx, ptr[0..len], by, out);
}

// --- compose: a fixed argument, an injected one and two inputs ---------------

fn cappedSum(cap: u32, factor: Scale, sum: u64, value: u32) u64 {
    return sum +% @min(cap, factor.by *% value);
}

pub fn groupedFold(comptime with_zrx: bool, items: []const u32, by: u32, out: *u64) void {
    if (with_zrx) {
        const total = zrx.compose(.{
            .{ zrx.constant(100), zrx.inject, collections.itself, increment },
            cappedSum,
        });
        run(program(fromSlice(items), .{ fold(0, total), forEach(store) }), .{ Scale{ .by = by }, Result{ .out = out } });
    } else {
        var sum: u64 = 0;
        for (items) |value| sum +%= @min(100, by *% (value +% 1));
        out.* = sum;
    }
}

export fn same_grouped_fold(ptr: [*]const u32, len: usize, by: u32, out: *u64) void {
    groupedFold(exported_with_zrx, ptr[0..len], by, out);
}

pub fn groupedType(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const narrow = zrx.compose(.{ .{ zrx.constant(u8), collections.itself }, std.math.lossyCast });
        run(program(fromSlice(items), .{ map(narrow), fold(@as(u64, 0), addByte), forEach(store) }), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (items) |value| sum +%= std.math.lossyCast(u8, value);
        out.* = sum;
    }
}

fn addByte(sum: u64, value: u8) u64 {
    return sum +% value;
}

export fn same_grouped_type(ptr: [*]const u32, len: usize, out: *u64) void {
    groupedType(exported_with_zrx, ptr[0..len], out);
}

pub const Invoice = extern struct { quantity: u32, line: extern struct { price: u32, fee: u32 } };

fn charged(price: u32, quantity: u32, fee: u32) u32 {
    return price *% quantity +% fee;
}

pub fn projectedFields(comptime with_zrx: bool, items: []const Invoice, out: *u64) void {
    if (with_zrx) {
        const it = collections.itself;
        const amount = zrx.compose(.{
            zrx.fields(.{ .{ .line, .price }, .quantity, .{ .line, .fee } }),
            .{ it, it, it },
            charged,
        });
        run(program(fromSlice(items), .{ map(amount), fold(@as(u64, 0), add), forEach(store) }), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (items) |item| sum +%= charged(item.line.price, item.quantity, item.line.fee);
        out.* = sum;
    }
}

/// Both loops read the twelve bytes of each invoice. In LLVM IR the
/// pipeline loads the two fields of line together and splits them, while
/// the hand loop loads each field separately.
export fn lean_fields(ptr: [*]const Invoice, len: usize, out: *u64) void {
    projectedFields(exported_with_zrx, ptr[0..len], out);
}

pub fn groupedOrders(comptime with_zrx: bool, orders: []const Order, by: u32, out: *u64) void {
    if (with_zrx) {
        const total = zrx.compose(.{
            .{ zrx.constant(100), zrx.inject, collections.itself, zrx.field(.price) },
            cappedSum,
        });
        run(program(fromSlice(orders), .{ fold(0, total), forEach(store) }), .{ Scale{ .by = by }, Result{ .out = out } });
    } else {
        var sum: u64 = 0;
        for (orders) |order| sum +%= @min(100, by *% order.price);
        out.* = sum;
    }
}

/// LLVM IR loads an Order and extracts price in the pipeline. The hand
/// loop loads price directly. Both lower to 32-bit field loads on the
/// two targets here. On x86_64 the unroll factors differ too.
export fn lean_grouped_orders(ptr: [*]const Order, len: usize, by: u32, out: *u64) void {
    groupedOrders(exported_with_zrx, ptr[0..len], by, out);
}

pub const Triple = struct { u32, u32, u32 };

fn sumThree(a: u32, b: u32, c: u32) u32 {
    return a +% b +% c;
}

pub fn groupedTuple(comptime with_zrx: bool, rows: []const Triple, out: *u64) void {
    if (with_zrx) {
        const row = zrx.compose(.{ .{ increment, triple, collections.itself }, sumThree });
        run(program(fromSlice(rows), .{ map(row), fold(@as(u64, 0), add), forEach(store) }), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (rows) |row| sum +%= sumThree(increment(row[0]), triple(row[1]), row[2]);
        out.* = sum;
    }
}

export fn same_grouped_tuple(ptr: [*]const Triple, len: usize, out: *u64) void {
    groupedTuple(exported_with_zrx, ptr[0..len], out);
}

// --- nested pipes and provide -------------------------------------------------

pub fn nestedProvide(comptime with_zrx: bool, items: []const u32, by: u32, out: *u64) void {
    if (with_zrx) {
        const scaled = pipe(.{map(scale)});
        const even = pipe(.{ scaled, pipe(.{filter(isEven)}) });
        const total = pipe(.{ even, pipe(.{ fold(@as(u64, 0), add), forEach(store) }) });
        run(program(fromSlice(items), total).provide(.{ Scale{ .by = by }, Result{ .out = out } }), .{});
    } else {
        var sum: u64 = 0;
        for (items) |value| {
            const scaled = value *% by;
            if (scaled % 2 == 0) sum +%= scaled;
        }
        out.* = sum;
    }
}

export fn same_nested_provide(ptr: [*]const u32, len: usize, by: u32, out: *u64) void {
    nestedProvide(exported_with_zrx, ptr[0..len], by, out);
}

// --- route with rejoining cases -------------------------------------------------

fn triple(value: u32) u32 {
    return value *% 3;
}
fn increment(value: u32) u32 {
    return value +% 1;
}

pub fn routed(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{
            route(.{ when(isEven, .{map(triple)}), otherwise(.{map(increment)}) }),
            fold(@as(u64, 0), add),
            forEach(store),
        });
        run(program(fromSlice(items), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (items) |value| {
            sum +%= if (value % 2 == 0) value *% 3 else value +% 1;
        }
        out.* = sum;
    }
}

export fn same_route(ptr: [*]const u32, len: usize, out: *u64) void {
    routed(exported_with_zrx, ptr[0..len], out);
}

// --- route by what a predicate finds --------------------------------------------

/// The half of an even value: a predicate that finds what the case goes on with.
fn half(value: u32) ?u32 {
    return if (value % 2 == 0) value / 2 else null;
}
fn halfAndValue(even: zrx.Found(u32, u32)) u32 {
    return even.found +% even.item;
}

pub fn routedFound(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{
            route(.{ when(half, .{map(halfAndValue)}), otherwise(.{map(increment)}) }),
            fold(@as(u64, 0), add),
            forEach(store),
        });
        run(program(fromSlice(items), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (items) |value| {
            sum +%= if (half(value)) |found| found +% value else value +% 1;
        }
        out.* = sum;
    }
}

export fn same_route_found(ptr: [*]const u32, len: usize, out: *u64) void {
    routedFound(exported_with_zrx, ptr[0..len], out);
}

/// The same, where `all` asks a predicate first and answers what its last one found.
pub fn routedGuarded(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{
            route(.{ when(zrx.all(.{ isLarge, half }), .{map(halfAndValue)}), otherwise(.{map(increment)}) }),
            fold(@as(u64, 0), add),
            forEach(store),
        });
        run(program(fromSlice(items), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (items) |value| {
            if (value >= 6) {
                if (half(value)) |found| {
                    sum +%= found +% value;
                    continue;
                }
            }
            sum +%= value +% 1;
        }
        out.* = sum;
    }
}

export fn same_route_guarded(ptr: [*]const u32, len: usize, out: *u64) void {
    routedGuarded(exported_with_zrx, ptr[0..len], out);
}

// --- branch into two folds --------------------------------------------------------

pub fn branched(comptime with_zrx: bool, items: []const u32, first: *u64, second: *u64) void {
    if (with_zrx) {
        const totals = pipe(.{branch(.{
            .{ fold(@as(u64, 0), add), forEach(store) },
            pipe(.{ filter(isEven), map(triple), fold(@as(u64, 0), add), forEach(storeSecond) }),
        })});
        run(program(fromSlice(items), totals), .{ Result{ .out = first }, Second{ .out = second } });
    } else {
        var sum: u64 = 0;
        var evens: u64 = 0;
        for (items) |value| {
            sum +%= value;
            if (value % 2 == 0) evens +%= value *% 3;
        }
        first.* = sum;
        second.* = evens;
    }
}

export fn same_branch(ptr: [*]const u32, len: usize, first: *u64, second: *u64) void {
    branched(exported_with_zrx, ptr[0..len], first, second);
}

// --- flatten ------------------------------------------------------------------------

pub fn flattened(comptime with_zrx: bool, rows: []const [4]u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ flatten(), filter(isLarge), fold(@as(u64, 0), add), forEach(store) });
        run(program(fromSlice(rows), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (rows) |row| {
            for (row) |value| {
                if (value >= 6) sum +%= value;
            }
        }
        out.* = sum;
    }
}

export fn same_flatten(ptr: [*]const [4]u32, len: usize, out: *u64) void {
    flattened(exported_with_zrx, ptr[0..len], out);
}

// --- checked arithmetic (zrx.ext.math) ------------------------------------------------------------

/// The checked forms: the first result that does not fit ends the run, and
/// whether it came to its end is the result.
///
/// This fixture stands before the first one that names an error, on
/// purpose. It brings `error.Overflow` into the file, and the integer
/// behind an error is given out as the compiler comes to it, the fixtures
/// at the end of the file first: after them, this one shifted the errors of
/// `same_recover_fail`, `same_rescue` and `same_require`, and with them the
/// form the optimizer gives their comparisons (see `required`).
pub fn mathChecked(comptime with_zrx: bool, items: []const u32, out: *u32) bool {
    if (with_zrx) {
        const total = pipe(.{
            map(zrx.ext.math.checked.mul(3)),
            map(zrx.ext.math.checked.add(7)),
            map(zrx.ext.math.checked.pow(2)),
            fold(0, zrx.ext.math.checked.sum),
            forEach(storeNarrow),
        });
        return ran(program(fromSlice(items), total), .{Narrow{ .out = out }});
    } else {
        var sum: u32 = 0;
        for (items) |value| {
            const tripled = std.math.mul(u32, value, 3) catch return false;
            const raised = std.math.add(u32, tripled, 7) catch return false;
            const squared = std.math.mul(u32, raised, raised) catch return false;
            sum = std.math.add(u32, sum, squared) catch return false;
        }
        out.* = sum;
        return true;
    }
}

const Narrow = struct { out: *u32 };
fn storeNarrow(result: Narrow, value: u32) void {
    result.out.* = value;
}

export fn same_math_checked(ptr: [*]const u32, len: usize, out: *u32) bool {
    return mathChecked(exported_with_zrx, ptr[0..len], out);
}

// --- recover --------------------------------------------------------------------------

const Rejected = struct { count: *u32 };
/// A value that was too small, as its error path sees it.
const TooSmall = zrx.Failed(error{TooSmall}, u32);

fn checked(value: u32) error{TooSmall}!u32 {
    if (value < 10) return error.TooSmall;
    return value;
}
fn countRejected(rejected: Rejected, _: TooSmall) void {
    rejected.count.* +%= 1;
}
fn accumulate(result: Result, value: u32) void {
    result.out.* +%= value;
}

pub fn recovered(comptime with_zrx: bool, items: []const u32, rejected: *u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ recover(error{TooSmall}, .{forEach(countRejected)}), map(checked), tap(accumulate), drain() });
        run(program(fromSlice(items), total), .{ Rejected{ .count = rejected }, Result{ .out = out } });
    } else {
        for (items) |value| {
            if (value < 10) {
                rejected.* +%= 1;
            } else {
                out.* +%= value;
            }
        }
    }
}

export fn same_recover(ptr: [*]const u32, len: usize, rejected: *u32, out: *u64) void {
    recovered(exported_with_zrx, ptr[0..len], rejected, out);
}

fn tooSmall(failed: TooSmall) u32 {
    return failed.item;
}
fn countOne(count: u32, _: u32) u32 {
    return count +% 1;
}
fn storeCount(rejected: Rejected, count: u32) void {
    rejected.count.* = count;
}

/// An error path with stages, state and an end of the stream of its own:
/// the even ones among the values that were too small, counted.
pub fn recoveredInto(comptime with_zrx: bool, items: []const u32, rejected: *u32, out: *u64) void {
    if (with_zrx) {
        const counted = pipe(.{ map(tooSmall), filter(isEven), fold(@as(u32, 0), countOne), forEach(storeCount) });
        const total = pipe(.{ recover(error{TooSmall}, counted), map(checked), fold(@as(u64, 0), add), forEach(store) });
        run(program(fromSlice(items), total), .{ Rejected{ .count = rejected }, Result{ .out = out } });
    } else {
        var sum: u64 = 0;
        var even: u32 = 0;
        for (items) |value| {
            if (value < 10) {
                if (value % 2 == 0) even +%= 1;
            } else {
                sum +%= value;
            }
        }
        rejected.* = even;
        out.* = sum;
    }
}

/// `lean`, not `same`: the pipeline keeps the branches of its two paths
/// where the optimizer turns the loop's inner `if` into selects.
export fn lean_recover_path(ptr: [*]const u32, len: usize, rejected: *u32, out: *u64) void {
    recoveredInto(exported_with_zrx, ptr[0..len], rejected, out);
}

/// An error path that wants no more ends the stream: the first value that
/// is too small is counted, and nothing after it is looked at.
pub fn recoveredOnce(comptime with_zrx: bool, items: []const u32, rejected: *u32, out: *u64) void {
    if (with_zrx) {
        const first = pipe(.{ take(1), forEach(countRejected) });
        const total = pipe(.{ recover(error{TooSmall}, first), map(checked), fold(@as(u64, 0), add), forEach(store) });
        run(program(fromSlice(items), total), .{ Rejected{ .count = rejected }, Result{ .out = out } });
    } else {
        var sum: u64 = 0;
        for (items) |value| {
            if (value < 10) {
                rejected.* +%= 1;
                break;
            }
            sum +%= value;
        }
        out.* = sum;
    }
}

export fn same_recover_stop(ptr: [*]const u32, len: usize, rejected: *u32, out: *u64) void {
    recoveredOnce(exported_with_zrx, ptr[0..len], rejected, out);
}

/// A zero is not a rejection: the error path fails the run for it.
fn countOrFail(rejected: Rejected, failed: TooSmall) error{Zero}!void {
    if (failed.item == 0) return error.Zero;
    rejected.count.* +%= 1;
}

/// An error path that fails the run. Whether it did is the result.
pub fn recoveredOrFailed(comptime with_zrx: bool, items: []const u32, rejected: *u32, out: *u64) bool {
    if (with_zrx) {
        const total = pipe(.{ recover(error{TooSmall}, .{forEach(countOrFail)}), map(checked), tap(accumulate), drain() });
        return !ran(program(fromSlice(items), total), .{ Rejected{ .count = rejected }, Result{ .out = out } });
    } else {
        for (items) |value| {
            if (value < 10) {
                if (value == 0) return true;
                rejected.* +%= 1;
            } else {
                out.* +%= value;
            }
        }
        return false;
    }
}

export fn same_recover_fail(ptr: [*]const u32, len: usize, rejected: *u32, out: *u64) bool {
    return recoveredOrFailed(exported_with_zrx, ptr[0..len], rejected, out);
}

// --- rescue -----------------------------------------------------------------------------

const Failure = struct { seen: *bool };

/// Names every error of the run: with it bound, nothing is left to return.
fn noteFailure(failure: Failure, err: anytype) void {
    switch (err) {
        error.Zero => failure.seen.* = true,
    }
}

/// The failure of the run goes to a binding instead of to the caller.
pub fn rescued(comptime with_zrx: bool, items: []const u32, rejected: *u32, out: *u64, failed: *bool) void {
    if (with_zrx) {
        const total = pipe(.{ recover(error{TooSmall}, .{forEach(countOrFail)}), map(checked), tap(accumulate), drain() });
        run(program(fromSlice(items), total), .{
            Rejected{ .count = rejected },
            Result{ .out = out },
            Failure{ .seen = failed },
            zrx.rescue(noteFailure),
        });
    } else {
        for (items) |value| {
            if (value < 10) {
                if (value == 0) {
                    failed.* = true;
                    return;
                }
                rejected.* +%= 1;
            } else {
                out.* +%= value;
            }
        }
    }
}

export fn same_rescue(ptr: [*]const u32, len: usize, rejected: *u32, out: *u64, failed: *bool) void {
    rescued(exported_with_zrx, ptr[0..len], rejected, out, failed);
}

// --- the process: its exit status (zrx.ext.process) -------------------------------------

const process = zrx.ext.process;
pub const Exit = process.Exit;

fn admitted(value: u32) error{ Zero, TooLarge }!u32 {
    if (value == 0) return error.Zero;
    if (value > 1000) return error.TooLarge;
    return value;
}

/// A run that fails leaves a status: through `process.fail` as the rescue of
/// the run, and by hand where the loop fails.
pub fn exited(comptime with_zrx: bool, items: []const u32, out: *u64, exit: *Exit) void {
    if (with_zrx) {
        const total = pipe(.{ map(admitted), tap(accumulate), drain() });
        program(fromSlice(items), total).run(.{
            Result{ .out = out },
            exit,
            zrx.rescue(process.fail(.{ .status = 2, .prefix = null })),
        });
    } else {
        for (items) |value| {
            if (value >= 1 and value <= 1000) {
                out.* +%= value;
            } else {
                exit.code = 2;
                return;
            }
        }
    }
}

export fn same_process_fail_silent(ptr: [*]const u32, len: usize, out: *u64, exit: *Exit) void {
    exited(exported_with_zrx, ptr[0..len], out, exit);
}

/// The line that names the error, for one the caller hands over: a program
/// of one item, as an app says what failed before there was a run. The
/// error is a parameter so that its number is in neither variant: errors
/// are numbered per compilation, and the two variants are two. Formatting
/// is a call into `std.Io.Writer` in both, as in `printed`.
///
/// As the rescue of `exited`, `process.fail(.{ .status = 2, .prefix = "fatal" })`
/// was compared once with the function one writes in its place: the same
/// 145 instructions, but for those numbers.
pub fn refused(comptime with_zrx: bool, err: anyerror, exit: *Exit, writer: *std.Io.Writer) void {
    if (with_zrx) {
        program(zrx.fromValue(err), .{forEach(process.fail(.{ .status = 2, .prefix = "fatal" }))}).run(.{
            exit,
            zrx.ext.process.Stderr{ .writer = writer },
        });
    } else {
        exit.code = 2;
        writer.print("fatal: {f}\n", .{std.ascii.hexEscape(@errorName(err), .lower)}) catch return;
        writer.flush() catch {};
    }
}

export fn same_process_fail(code: u16, exit: *Exit, writer: *std.Io.Writer) void {
    refused(exported_with_zrx, @errorFromInt(code), exit, writer);
}

fn overLimit(value: u32) bool {
    return value > 1000;
}

/// A run that finishes, but not with everything: every value is added up,
/// and one over the limit raises the status. `process.status(3)` against
/// the `@max` one writes where the value is seen.
pub fn judged(comptime with_zrx: bool, items: []const u32, out: *u64, exit: *Exit) void {
    if (with_zrx) {
        const total = pipe(.{
            tap(accumulate),
            filter(overLimit),
            forEach(process.status(3)),
        });
        program(fromSlice(items), total).run(.{ Result{ .out = out }, exit });
    } else {
        for (items) |value| {
            out.* +%= value;
            if (value > 1000) exit.code = @max(exit.code, 3);
        }
    }
}

export fn same_process_status(ptr: [*]const u32, len: usize, out: *u64, exit: *Exit) void {
    judged(exported_with_zrx, ptr[0..len], out, exit);
}

// --- handler combinators ----------------------------------------------------------------

pub const Order = extern struct { id: u32, price: u32 };

pub fn combined(comptime with_zrx: bool, orders: []const Order, out: *u64) void {
    if (with_zrx) {
        const wanted = zrx.all(.{
            zrx.compose(.{ zrx.field(.price), zrx.ge(100) }),
            zrx.not(zrx.compose(.{ zrx.field(.id), isEven })),
        });
        const total = pipe(.{ filter(wanted), map(zrx.field(.price)), fold(@as(u64, 0), add), forEach(store) });
        run(program(fromSlice(orders), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (orders) |order| {
            if (order.price >= 100 and order.id % 2 != 0) sum +%= order.price;
        }
        out.* = sum;
    }
}

/// `lean`, not `same`: the pipeline reads the whole order once where the loop
/// reads its two fields separately; the pipeline comes out shorter.
export fn lean_combinators(ptr: [*]const Order, len: usize, out: *u64) void {
    combined(exported_with_zrx, ptr[0..len], out);
}

// --- early stop -----------------------------------------------------------------------------

pub fn taken(comptime with_zrx: bool, items: []const u32, limit: usize, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ filter(isEven), take(limit), fold(@as(u64, 0), add), forEach(store) });
        run(program(fromSlice(items), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        var remaining = limit;
        for (items) |value| {
            if (value % 2 != 0) continue;
            if (remaining == 0) break;
            remaining -= 1;
            sum +%= value;
            if (remaining == 0) break;
        }
        out.* = sum;
    }
}

/// `lean`, not `same`: the optimizer picks a different loop form for the
/// early exit; the machine code is the same length either way.
export fn lean_take(ptr: [*]const u32, len: usize, limit: usize, out: *u64) void {
    taken(exported_with_zrx, ptr[0..len], limit, out);
}

// --- scan ---------------------------------------------------------------------------------------

fn addWide(sum: u64, value: u64) u64 {
    return sum +% value;
}

/// The sum of all prefix sums.
pub fn scanned(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ zrx.scan(@as(u64, 0), add), fold(@as(u64, 0), addWide), forEach(store) });
        run(program(fromSlice(items), total), .{Result{ .out = out }});
    } else {
        var prefix: u64 = 0;
        var sum: u64 = 0;
        for (items) |value| {
            prefix +%= value;
            sum +%= prefix;
        }
        out.* = sum;
    }
}

export fn same_scan(ptr: [*]const u32, len: usize, out: *u64) void {
    scanned(exported_with_zrx, ptr[0..len], out);
}

// --- skip ---------------------------------------------------------------------------------------

pub fn skipped(comptime with_zrx: bool, items: []const u32, count: usize, out: *u64) void {
    if (with_zrx) {
        // A filter keeps skip on its ordinary, per-item path.
        const total = pipe(.{ filter(isEven), zrx.skip(count), fold(@as(u64, 0), add), forEach(store) });
        run(program(fromSlice(items), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        var remaining = count;
        for (items) |value| {
            if (!isEven(value)) continue;
            if (remaining != 0) {
                remaining -= 1;
                continue;
            }
            sum +%= value;
        }
        out.* = sum;
    }
}

export fn same_skip(ptr: [*]const u32, len: usize, count: usize, out: *u64) void {
    skipped(exported_with_zrx, ptr[0..len], count, out);
}

/// Compare the leading operators with directly slicing at runtime bounds.
pub fn windowed(comptime with_zrx: bool, items: []const u32, offset: usize, limit: usize, out: *u64) void {
    if (with_zrx) {
        const window = pipe(.{ zrx.skip(offset), take(limit) });
        run(program(fromSlice(items), .{ window, fold(@as(u64, 0), add), forEach(store) }), .{Result{ .out = out }});
    } else {
        const rest = items[@min(offset, items.len)..];
        var sum: u64 = 0;
        for (rest[0..@min(limit, rest.len)]) |item| sum +%= item;
        out.* = sum;
    }
}

export fn same_slice_window(ptr: [*]const u32, len: usize, offset: usize, limit: usize, out: *u64) void {
    windowed(exported_with_zrx, ptr[0..len], offset, limit, out);
}

// --- takeWhile ----------------------------------------------------------------------------------

const Limit = struct { below: u32 };

fn isBelow(limit: Limit, value: u32) bool {
    return value < limit.below;
}

pub fn takenWhile(comptime with_zrx: bool, items: []const u32, below: u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ zrx.takeWhile(isBelow), fold(@as(u64, 0), add), forEach(store) });
        run(program(fromSlice(items), total), .{ Limit{ .below = below }, Result{ .out = out } });
    } else {
        var sum: u64 = 0;
        for (items) |value| {
            if (value >= below) break;
            sum +%= value;
        }
        out.* = sum;
    }
}

export fn same_take_while(ptr: [*]const u32, len: usize, below: u32, out: *u64) void {
    takenWhile(exported_with_zrx, ptr[0..len], below, out);
}

// --- time (zrx.ext.time) --------------------------------------------------------------------------

const time = zrx.ext.time;

/// The low bits of a time: enough to show that the time read was the one used.
fn timeBits(at: std.Io.Timestamp) u64 {
    return @truncate(@as(u96, @bitCast(at.nanoseconds)));
}

fn addStamped(sum: u64, pair: time.Stamped(u32)) u64 {
    return sum +% timeBits(pair.at) +% pair.item;
}

fn stampedNow(io: std.Io, value: u32) time.Stamped(u32) {
    return .{ .at = std.Io.Clock.awake.now(io), .item = value };
}

/// Reading the clock is a call through the `std.Io` in both variants; what
/// must match is everything around it. The pair is built by a function by
/// hand as well: written in place, the slot the clock writes its answer to
/// is declared under another type, which is all that then differs.
pub fn stamped(comptime with_zrx: bool, items: []const u32, io: std.Io, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ map(time.stamp(.awake)), fold(@as(u64, 0), addStamped), forEach(store) });
        run(program(fromSlice(items), total), .{ io, Result{ .out = out } });
    } else {
        var sum: u64 = 0;
        for (items) |value| sum = addStamped(sum, stampedNow(io, value));
        out.* = sum;
    }
}

export fn same_time_stamp(ptr: [*]const u32, len: usize, io: *const std.Io, out: *u64) void {
    stamped(exported_with_zrx, ptr[0..len], io.*, out);
}

pub const throttle_window: std.Io.Duration = .fromMilliseconds(100);

/// Both read the clock into 63 bits, as the stage does and says why, and
/// keep the time the last item passed.
pub fn throttled(comptime with_zrx: bool, items: []const u32, io: std.Io, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ time.throttle(throttle_window), fold(@as(u64, 0), add), forEach(store) });
        run(program(fromSlice(items), total), .{ io, Result{ .out = out } });
    } else {
        var sum: u64 = 0;
        var passed_at: u64 = 1 << 63;
        for (items) |value| {
            const now: u64 = std.math.lossyCast(u63, std.Io.Clock.awake.now(io).nanoseconds);
            if (now -% passed_at < throttle_window.nanoseconds) continue;
            passed_at = now;
            sum +%= value;
        }
        out.* = sum;
    }
}

export fn same_time_throttle(ptr: [*]const u32, len: usize, io: *const std.Io, out: *u64) void {
    throttled(exported_with_zrx, ptr[0..len], io.*, out);
}

// --- batch --------------------------------------------------------------------------------------

/// The largest item of a group, times how many items the group has.
fn weigh(group: []const u32) u64 {
    var largest: u32 = 0;
    for (group) |value| largest = @max(largest, value);
    return @as(u64, largest) *% group.len;
}

fn weighBatch(group: zrx.Batch(u32, 4)) u64 {
    return weigh(group.slice());
}

pub fn batched(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ zrx.batch(4), map(weighBatch), fold(@as(u64, 0), addWide), forEach(store) });
        run(program(fromSlice(items), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        var group: [4]u32 = undefined;
        var len: usize = 0;
        for (items) |value| {
            group[len] = value;
            len += 1;
            if (len == group.len) {
                sum +%= weigh(&group);
                len = 0;
            }
        }
        if (len != 0) sum +%= weigh(group[0..len]);
        out.* = sum;
    }
}

/// `lean`, not `same`: both variants are the same size, but the optimizer
/// unrolls the two differently around the four-item buffer.
export fn lean_batch(ptr: [*]const u32, len: usize, out: *u64) void {
    batched(exported_with_zrx, ptr[0..len], out);
}

// --- resource -----------------------------------------------------------------------------------

const Ledger = struct { opened: *u32, closed: *u32 };
const Session = struct { bias: u32 };

fn open(ledger: Ledger) Session {
    ledger.opened.* +%= 1;
    return .{ .bias = ledger.opened.* };
}
fn close(ledger: Ledger, session: Session) void {
    ledger.closed.* +%= session.bias;
}
fn biased(session: Session, value: u32) u32 {
    return value +% session.bias;
}

pub fn withResource(comptime with_zrx: bool, items: []const u32, opened: *u32, closed: *u32, out: *u64) void {
    const ledger: Ledger = .{ .opened = opened, .closed = closed };
    if (with_zrx) {
        const total = pipe(.{ map(biased), fold(@as(u64, 0), add), forEach(store) });
        run(program(fromSlice(items), total).provide(.{zrx.resource(open, close)}), .{ ledger, Result{ .out = out } });
    } else {
        const session = open(ledger);
        defer close(ledger, session);
        var sum: u64 = 0;
        for (items) |value| sum +%= value +% session.bias;
        out.* = sum;
    }
}

export fn same_resource(ptr: [*]const u32, len: usize, opened: *u32, closed: *u32, out: *u64) void {
    withResource(exported_with_zrx, ptr[0..len], opened, closed, out);
}

// --- bindings in any order ----------------------------------------------------------------------

const Rate = struct { by: u32 };

fn rateOf(session: Session) Rate {
    return .{ .by = session.bias +% 1 };
}
fn never(ledger: Ledger) Scale {
    ledger.closed.* = 0;
    return .{ .by = 0 };
}
fn scaledAtRate(factor: Scale, rate: Rate, value: u32) u32 {
    return value *% factor.by +% rate.by;
}

/// The rate needs the session, which needs the ledger: written the other way
/// round, in `provide` and in `run`. The default scale is replaced and never
/// acquired. The order is worked out at compile time and leaves nothing behind.
pub fn withBindings(comptime with_zrx: bool, items: []const u32, by: u32, opened: *u32, closed: *u32, out: *u64) void {
    const ledger: Ledger = .{ .opened = opened, .closed = closed };
    if (with_zrx) {
        const total = pipe(.{ map(scaledAtRate), fold(@as(u64, 0), add), forEach(store) });
        const app = program(fromSlice(items), total).provide(.{ zrx.resource(rateOf, null), zrx.resource(never, null) });
        run(app, .{ zrx.resource(open, close), Scale{ .by = by }, Result{ .out = out }, ledger });
    } else {
        const session = open(ledger);
        defer close(ledger, session);
        const rate = session.bias +% 1;
        var sum: u64 = 0;
        for (items) |value| sum +%= value *% by +% rate;
        out.* = sum;
    }
}

export fn same_bindings(ptr: [*]const u32, len: usize, by: u32, opened: *u32, closed: *u32, out: *u64) void {
    withBindings(exported_with_zrx, ptr[0..len], by, opened, closed, out);
}

// --- print --------------------------------------------------------------------------------------

/// Formatting is a call into `std.Io.Writer` in both variants; what must match
/// is everything around it. A failed write is noted in `failed`: by the
/// rescue of the run, and by hand where it happens.
pub fn printed(comptime with_zrx: bool, items: []const u32, writer: *std.Io.Writer, failed: *bool) void {
    if (with_zrx) {
        const lines = pipe(.{ filter(isEven), zrx.print(*std.Io.Writer, "{d}\n") });
        program(fromSlice(items), lines).run(.{ writer, Outcome{ .failed = failed }, zrx.rescue(noteFailed) });
    } else {
        for (items) |value| {
            if (value % 2 != 0) continue;
            writer.print("{d}\n", .{value}) catch {
                failed.* = true;
                return;
            };
            writer.flush() catch {
                failed.* = true;
                return;
            };
        }
        writer.flush() catch {
            failed.* = true;
        };
    }
}

export fn same_print(ptr: [*]const u32, len: usize, writer: *std.Io.Writer, failed: *bool) void {
    printed(exported_with_zrx, ptr[0..len], writer, failed);
}

/// `write` is `print` without the flush after each item. Its format differs
/// from the one in `printed` on purpose: two callers of one instantiation of
/// `std.Io.Writer.print` keep it out of line under a compiler-chosen name,
/// which differs between the two variants.
pub fn written(comptime with_zrx: bool, items: []const u32, writer: *std.Io.Writer, failed: *bool) void {
    if (with_zrx) {
        const lines = pipe(.{ filter(isEven), zrx.write(*std.Io.Writer, "{d},") });
        program(fromSlice(items), lines).run(.{ writer, Outcome{ .failed = failed }, zrx.rescue(noteFailed) });
    } else {
        for (items) |value| {
            if (value % 2 != 0) continue;
            writer.print("{d},", .{value}) catch {
                failed.* = true;
                return;
            };
        }
        writer.flush() catch {
            failed.* = true;
        };
    }
}

export fn same_write(ptr: [*]const u32, len: usize, writer: *std.Io.Writer, failed: *bool) void {
    written(exported_with_zrx, ptr[0..len], writer, failed);
}

// --- reduce -------------------------------------------------------------------------------------

fn widest(most: u32, value: u32) u32 {
    return @max(most, value);
}

/// The largest value of every row, summed.
pub fn reduced(comptime with_zrx: bool, rows: []const [4]u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ map(zrx.reduce(0, widest)), fold(@as(u64, 0), add), forEach(store) });
        run(program(fromSlice(rows), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (rows) |row| {
            var most: u32 = 0;
            for (row) |value| most = @max(most, value);
            sum +%= most;
        }
        out.* = sum;
    }
}

export fn same_reduce(ptr: [*]const [4]u32, len: usize, out: *u64) void {
    reduced(exported_with_zrx, ptr[0..len], out);
}

const Cursor = struct {
    items: []const u32,

    pub fn next(self: *@This()) ?u32 {
        if (self.items.len == 0) return null;
        defer self.items = self.items[1..];
        return self.items[0];
    }
};

pub fn reducedCursor(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        run(program(zrx.fromValue(Cursor{ .items = items }), .{
            map(zrx.reduce(0, add)),
            forEach(store),
        }), .{Result{ .out = out }});
    } else {
        var cursor: Cursor = .{ .items = items };
        var total: u64 = 0;
        while (cursor.next()) |value| total +%= value;
        out.* = total;
    }
}

export fn same_reduce_iterator(ptr: [*]const u32, len: usize, out: *u64) void {
    reducedCursor(exported_with_zrx, ptr[0..len], out);
}

// --- orElse -------------------------------------------------------------------------------------

fn halved(_: error{TooSmall}, value: u32) u32 {
    return value / 2;
}
/// The same, as the end of an error path.
fn halvedFailure(failed: TooSmall) u32 {
    return failed.item / 2;
}

/// Small values count for half instead of being dropped.
pub fn fellBack(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ map(zrx.orElse(checked, halved)), fold(@as(u64, 0), add), forEach(store) });
        run(program(fromSlice(items), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (items) |value| sum +%= if (value < 10) value / 2 else value;
        out.* = sum;
    }
}

export fn same_or_else(ptr: [*]const u32, len: usize, out: *u64) void {
    fellBack(exported_with_zrx, ptr[0..len], out);
}

// --- require ------------------------------------------------------------------------------------

/// Large values summed, the others counted. The error is the one `recovered`
/// already has, on purpose: the integer behind an error shifts when the file
/// gains a name, and with it the form the optimizer gives the comparison in
/// `same_recover`.
pub fn required(comptime with_zrx: bool, items: []const u32, rejected: *u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ recover(error{TooSmall}, .{forEach(countRejected)}), map(zrx.require(zrx.ge(100), error.TooSmall)), tap(accumulate), drain() });
        run(program(fromSlice(items), total), .{ Rejected{ .count = rejected }, Result{ .out = out } });
    } else {
        for (items) |value| {
            if (value < 100) {
                rejected.* +%= 1;
            } else {
                out.* +%= value;
            }
        }
    }
}

export fn same_require(ptr: [*]const u32, len: usize, rejected: *u32, out: *u64) void {
    required(exported_with_zrx, ptr[0..len], rejected, out);
}

/// Halves summed, the values that have none counted: `require` over a
/// predicate that finds a value.
pub fn requiredFound(comptime with_zrx: bool, items: []const u32, rejected: *u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ recover(error{TooSmall}, .{forEach(countRejected)}), map(zrx.require(half, error.TooSmall)), tap(accumulate), drain() });
        run(program(fromSlice(items), total), .{ Rejected{ .count = rejected }, Result{ .out = out } });
    } else {
        for (items) |value| {
            if (half(value)) |found| {
                out.* +%= found;
            } else {
                rejected.* +%= 1;
            }
        }
    }
}

export fn same_require_found(ptr: [*]const u32, len: usize, rejected: *u32, out: *u64) void {
    requiredFound(exported_with_zrx, ptr[0..len], rejected, out);
}

// --- patterns of text (zrx.ext.pattern) -----------------------------------------------------------

const pattern = zrx.ext.pattern;

/// A text as a caller outside Zig hands one over.
pub const Text = extern struct { ptr: [*]const u8, len: usize };

fn bytes(text: Text) []const u8 {
    return text.ptr[0..text.len];
}
fn countText(count: u64, _: Text) u64 {
    return count +% 1;
}

const service_name = pattern.repeat(pattern.oneOf(.{ pattern.alnum, pattern.set("-_") }), .{ .min = 1 });

fn isServiceName(text: []const u8) bool {
    for (text) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return false;
    return text.len != 0;
}

/// How many of the texts are service names: a pattern as a `filter`.
pub fn namesCounted(comptime with_zrx: bool, texts: []const Text, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ filter(zrx.compose(.{ bytes, service_name })), fold(@as(u64, 0), countText), forEach(store) });
        run(program(fromSlice(texts), total), .{Result{ .out = out }});
    } else {
        var count: u64 = 0;
        for (texts) |text| {
            if (isServiceName(bytes(text))) count +%= 1;
        }
        out.* = count;
    }
}

/// `lean`, not `same`: a pattern carries its position through its parts and
/// asks at the end whether that is the end of the text, where the loop
/// leaves at the first byte that is wrong. What is done for a byte is the same.
export fn lean_pattern_filter(ptr: [*]const Text, len: usize, out: *u64) void {
    namesCounted(exported_with_zrx, ptr[0..len], out);
}

const item_path = pattern.seq(.{ "/items/", pattern.extract(.id, pattern.int(u32)) });

fn itemId(text: []const u8) ?u32 {
    const prefix = "/items/";
    if (!std.mem.startsWith(u8, text, prefix)) return null;
    var id: u32 = 0;
    for (text[prefix.len..]) |c| {
        if (!std.ascii.isDigit(c)) return null;
        id = std.math.mul(u32, id, 10) catch return null;
        id = std.math.add(u32, id, c - '0') catch return null;
    }
    return if (text.len == prefix.len) null else id;
}
fn addId(sum: u64, item: anytype) u64 {
    return sum +% item.found.id;
}

/// The ids of the texts that are item paths summed, the other texts
/// counted: a pattern that extracts, as the predicate of a case.
pub fn pathsRouted(comptime with_zrx: bool, texts: []const Text, ids: *u64, others: *u64) void {
    if (with_zrx) {
        const sorted = pipe(.{route(.{
            when(zrx.compose(.{ bytes, item_path }), .{ fold(@as(u64, 0), addId), forEach(store) }),
            otherwise(.{ fold(@as(u64, 0), countText), forEach(storeSecond) }),
        })});
        run(program(fromSlice(texts), sorted), .{ Result{ .out = ids }, Second{ .out = others } });
    } else {
        var sum: u64 = 0;
        var rest: u64 = 0;
        for (texts) |text| {
            if (itemId(bytes(text))) |id| sum +%= id else rest +%= 1;
        }
        ids.* = sum;
        others.* = rest;
    }
}

/// `lean`, not `same`, for the reason given at `lean_pattern_filter`: the
/// prefix is not cut off, the position goes on from behind it.
export fn lean_pattern_route(ptr: [*]const Text, len: usize, ids: *u64, others: *u64) void {
    pathsRouted(exported_with_zrx, ptr[0..len], ids, others);
}

const reading = pattern.seq(.{ pattern.extract(.ts_ms, pattern.int(u64)), ",", pattern.extract(.temp_mc, pattern.int(i32)) });
const InvalidReading = zrx.Failed(error{TooSmall}, Text);

fn readingOf(text: []const u8) ?struct { ts_ms: u64, temp_mc: i32 } {
    var at: usize = 0;
    var ts_ms: u64 = 0;
    while (at < text.len and std.ascii.isDigit(text[at])) : (at += 1) {
        ts_ms = std.math.mul(u64, ts_ms, 10) catch return null;
        ts_ms = std.math.add(u64, ts_ms, text[at] - '0') catch return null;
    }
    if (at == 0 or at == text.len or text[at] != ',') return null;
    at += 1;
    const negative = at < text.len and text[at] == '-';
    if (negative) at += 1;
    const from = at;
    var temp_mc: i32 = 0;
    while (at < text.len and std.ascii.isDigit(text[at])) : (at += 1) {
        const next: i32 = text[at] - '0';
        temp_mc = std.math.mul(i32, temp_mc, 10) catch return null;
        temp_mc = (if (negative) std.math.sub(i32, temp_mc, next) else std.math.add(i32, temp_mc, next)) catch return null;
    }
    if (at == from or at != text.len) return null;
    return .{ .ts_ms = ts_ms, .temp_mc = temp_mc };
}
fn countInvalid(rejected: Rejected, _: InvalidReading) void {
    rejected.count.* +%= 1;
}
fn addTemperature(result: Result, found: anytype) void {
    result.out.* +%= @as(u32, @bitCast(found.temp_mc));
}

/// The temperatures of the readings summed, the texts that are no reading
/// counted: `require` over a pattern that extracts two numbers.
pub fn readingsRequired(comptime with_zrx: bool, texts: []const Text, rejected: *u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{
            recover(error{TooSmall}, .{forEach(countInvalid)}),
            map(zrx.require(zrx.compose(.{ bytes, reading }), error.TooSmall)),
            tap(addTemperature),
            drain(),
        });
        run(program(fromSlice(texts), total), .{ Rejected{ .count = rejected }, Result{ .out = out } });
    } else {
        for (texts) |text| {
            if (readingOf(bytes(text))) |found| {
                out.* +%= @as(u32, @bitCast(found.temp_mc));
            } else {
                rejected.* +%= 1;
            }
        }
    }
}

/// `lean`, not `same`: as many instructions as the scanner above, in another
/// order, as the pattern asks "is this the end" once where the scanner asks
/// it with the last number.
export fn lean_pattern_require(ptr: [*]const Text, len: usize, rejected: *u32, out: *u64) void {
    readingsRequired(exported_with_zrx, ptr[0..len], rejected, out);
}

/// A row of a file, as a line source emits it, and the name of a sensor.
pub const Row = zrx.Line(32);
pub const Sensor = zrx.Line(8);
const Latest = struct { sensor: *Sensor };

const letters = pattern.repeat(pattern.lower, .{ .min = 1 });
const named_reading = pattern.seq(.{ pattern.extract(.sensor, pattern.as(Sensor, letters)), ",", pattern.extract(.temp_mc, pattern.int(i32)) });

fn namedReadingOf(row: *const Row) ?struct { sensor: Sensor, temp_mc: i32 } {
    const text = row.text();
    var at: usize = 0;
    while (at < text.len and std.ascii.isLower(text[at])) at += 1;
    if (at == 0) return null;
    const sensor = Sensor.from(text[0..at]) catch return null;
    if (at == text.len or text[at] != ',') return null;
    at += 1;
    const negative = at < text.len and text[at] == '-';
    if (negative) at += 1;
    const from = at;
    var temp_mc: i32 = 0;
    while (at < text.len and std.ascii.isDigit(text[at])) : (at += 1) {
        const next: i32 = text[at] - '0';
        temp_mc = std.math.mul(i32, temp_mc, 10) catch return null;
        temp_mc = (if (negative) std.math.sub(i32, temp_mc, next) else std.math.add(i32, temp_mc, next)) catch return null;
    }
    if (at == from or at != text.len) return null;
    return .{ .sensor = sensor, .temp_mc = temp_mc };
}
fn noteReading(result: Result, latest: Latest, seen: anytype) void {
    result.out.* +%= @as(u32, @bitCast(seen.found.temp_mc));
    latest.sensor.* = seen.found.sensor;
}
fn countRow(second: Second, _: Row) void {
    second.out.* +%= 1;
}

/// The temperatures of the rows that are readings summed and the sensor of
/// the last one kept, the other rows counted: a pattern put to a line, which
/// keeps a name as a value.
pub fn rowsRouted(comptime with_zrx: bool, rows: []const Row, sum: *u64, sensor: *Sensor, others: *u64) void {
    if (with_zrx) {
        const sorted = pipe(.{route(.{
            when(named_reading, .{forEach(noteReading)}),
            otherwise(.{forEach(countRow)}),
        })});
        run(program(fromSlice(rows), sorted), .{ Result{ .out = sum }, Latest{ .sensor = sensor }, Second{ .out = others } });
    } else {
        for (rows) |*each| {
            // An item reaches a stage as a value: see `lean_pattern_line`.
            const row = each.*;
            if (namedReadingOf(&row)) |found| {
                sum.* +%= @as(u32, @bitCast(found.temp_mc));
                sensor.* = found.sensor;
            } else {
                others.* +%= 1;
            }
        }
    }
}

/// `lean`, not `same`, for the reason given at `lean_pattern_filter`.
///
/// The loop by hand copies each row before it reads it, which nobody would
/// write. An item goes from stage to stage as a value, and in this pipe
/// the optimizer does not take that copy out: one `memcpy` of the row,
/// with a function of one's own as the predicate just as with a pattern.
/// That is a measurement of this pipe, not a rule for others. It is in
/// both loops so that what is compared is the pattern. Without it the loop
/// by hand has 107 instructions and no copy. `same_line_reference` is the
/// pipe that has none either.
export fn lean_pattern_line(ptr: [*]const Row, len: usize, sum: *u64, sensor: *Sensor, others: *u64) void {
    rowsRouted(exported_with_zrx, ptr[0..len], sum, sensor, others);
}

fn allLower(row: *const Row) bool {
    for (row.text()) |c| if (!std.ascii.isLower(c)) return false;
    return row.len != 0;
}
fn lengthOfRow(row: *const Row) u64 {
    return row.len;
}

/// The lengths of the rows that are all letters, summed, where the items
/// are references to rows and not rows: a handler scans the bytes where
/// they are, and nothing is copied.
pub fn referencesScanned(comptime with_zrx: bool, rows: []const *const Row, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ filter(allLower), map(lengthOfRow), fold(@as(u64, 0), addWide), forEach(store) });
        run(program(fromSlice(rows), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (rows) |row| {
            if (allLower(row)) sum +%= row.len;
        }
        out.* = sum;
    }
}

export fn same_line_reference(ptr: [*]const *const Row, len: usize, out: *u64) void {
    referencesScanned(exported_with_zrx, ptr[0..len], out);
}

// --- text handlers and sources (zrx.ext.text) -----------------------------------------------------

const txt = zrx.ext.text;

fn addLength(sum: u64, piece: []const u8) u64 {
    return sum +% piece.len;
}
fn longer(longest: u64, piece: []const u8) u64 {
    return @max(longest, piece.len);
}

/// The length of all the texts without the blanks at their edges: `trim`
/// put to a text that stays where it is.
pub fn trimmedLength(comptime with_zrx: bool, texts: []const Text, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ map(bytes), map(txt.trim(" \t")), fold(@as(u64, 0), addLength), forEach(store) });
        run(program(fromSlice(texts), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (texts) |each| sum +%= std.mem.trim(u8, bytes(each), " \t").len;
        out.* = sum;
    }
}

export fn same_text_trim(ptr: [*]const Text, len: usize, out: *u64) void {
    trimmedLength(exported_with_zrx, ptr[0..len], out);
}

/// For every text its longest column, summed: `each` over `split`.
pub fn longestColumns(comptime with_zrx: bool, texts: []const Text, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{
            zrx.each(zrx.compose(.{ bytes, txt.split(",") }), .{fold(@as(u64, 0), longer)}),
            map(zrx.field(.item)),
            fold(@as(u64, 0), addWide),
            forEach(store),
        });
        run(program(fromSlice(texts), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (texts) |each| {
            var columns = std.mem.splitScalar(u8, bytes(each), ',');
            var longest: u64 = 0;
            while (columns.next()) |column| longest = @max(longest, column.len);
            sum +%= longest;
        }
        out.* = sum;
    }
}

/// The source is `std.mem.splitScalar` and the loop over it: no call and no
/// stack slot on either side.
export fn same_text_split(ptr: [*]const Text, len: usize, out: *u64) void {
    longestColumns(exported_with_zrx, ptr[0..len], out);
}

/// For every text its longest word, summed: `each` over `tokenize`.
pub fn longestWords(comptime with_zrx: bool, texts: []const Text, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{
            zrx.each(zrx.compose(.{ bytes, txt.tokenize(" \t") }), .{fold(@as(u64, 0), longer)}),
            map(zrx.field(.item)),
            fold(@as(u64, 0), addWide),
            forEach(store),
        });
        run(program(fromSlice(texts), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (texts) |each| {
            var words = std.mem.tokenizeAny(u8, bytes(each), " \t");
            var longest: u64 = 0;
            while (words.next()) |word| longest = @max(longest, word.len);
            sum +%= longest;
        }
        out.* = sum;
    }
}

export fn same_text_tokenize(ptr: [*]const Text, len: usize, out: *u64) void {
    longestWords(exported_with_zrx, ptr[0..len], out);
}

fn addBytes(sum: u64, row: Row) u64 {
    var next = sum;
    for (row.text()) |byte| next +%= byte;
    return next;
}

/// `trim` put to a line, by hand: see `same_text_trim_line`.
fn trimRow(data: struct { Row }) Row {
    const kept = std.mem.trim(u8, data[0].text(), " \t");
    var trimmed: Row = .{ .bytes = undefined, .len = kept.len };
    @memcpy(trimmed.bytes[0..kept.len], kept);
    return trimmed;
}

/// The bytes of the rows without the blanks at their edges, summed: `trim`
/// put to a line, which answers a line.
pub fn rowsTrimmed(comptime with_zrx: bool, rows: []const Row, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ map(txt.trim(" \t")), fold(@as(u64, 0), addBytes), forEach(store) });
        run(program(fromSlice(rows), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (rows) |row| sum = addBytes(sum, trimRow(.{row}));
        out.* = sum;
    }
}

/// The loop by hand trims each row in a function of its own, which it
/// gives the row as a tuple of one, as a handler is given its data. Written
/// inline, the two differ in where a stack slot begins and ends (a
/// function's slots are marked for each call once it is inlined) and in a
/// store of a zero that the pipe has not; given the row alone, in the type
/// of that stack slot and nothing else.
///
/// Measured on both sides, for this pipe and both targets: the row copied
/// once, into the tuple, and what is kept copied once, into the new line.
/// An item goes from stage to stage as a value, and in this pipe the
/// optimizer does not take the first copy out (see `lean_pattern_line`).
/// That is a measurement of this pipe, not a rule for others.
export fn same_text_trim_line(ptr: [*]const Row, len: usize, out: *u64) void {
    rowsTrimmed(exported_with_zrx, ptr[0..len], out);
}

/// The bytes of the rows in upper case, summed: `toUpper` put to a line.
pub fn rowsUpper(comptime with_zrx: bool, rows: []const Row, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ map(txt.toUpper), fold(@as(u64, 0), addBytes), forEach(store) });
        run(program(fromSlice(rows), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (rows) |*each| {
            var upper = each.*;
            for (upper.bytes[0..upper.len]) |*byte| byte.* = std.ascii.toUpper(byte.*);
            for (upper.text()) |byte| sum +%= byte;
        }
        out.* = sum;
    }
}

/// The loop by hand copies each row and converts the copy, where one would
/// convert the bytes as one reads them. An item reaches a stage as a value
/// (see `lean_pattern_line`), and the handler converts the one it was
/// given: in this pipe that is the row copied once, on both sides. With a
/// sink that stores the row, where this one reads it, the pipe measured
/// one copy of the row's bytes and one stack slot more than the loop by
/// hand (41 instructions to 35 on aarch64). `docs/spec-text.md` has both.
export fn same_text_upper(ptr: [*]const Row, len: usize, out: *u64) void {
    rowsUpper(exported_with_zrx, ptr[0..len], out);
}

// --- each ---------------------------------------------------------------------------------------

/// Some values and what their sum counts for.
pub const Group = extern struct { ptr: [*]const u32, len: usize, weight: u32 };

const Values = @TypeOf(fromSlice(@as([]const u32, &.{})));

fn valuesOf(group: Group) Values {
    return fromSlice(group.ptr[0..group.len]);
}
fn weighted(sum: zrx.Tagged(Group, u64)) u64 {
    return sum.item *% sum.source.weight;
}

/// For every group, the sum of its large values times its weight.
pub fn nested(comptime with_zrx: bool, groups: []const Group, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{
            zrx.each(valuesOf, .{ filter(isLarge), fold(@as(u64, 0), add) }),
            map(weighted),
            fold(@as(u64, 0), addWide),
            forEach(store),
        });
        run(program(fromSlice(groups), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (groups) |group| {
            var inner: u64 = 0;
            for (group.ptr[0..group.len]) |value| {
                if (value >= 6) inner +%= value;
            }
            sum +%= inner *% group.weight;
        }
        out.* = sum;
    }
}

export fn same_each(ptr: [*]const Group, len: usize, out: *u64) void {
    nested(exported_with_zrx, ptr[0..len], out);
}

// --- attempt ------------------------------------------------------------------------------------

/// Small values count for half; the others are tripled.
pub fn attempted(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{
            zrx.attempt(.{ map(checked), map(triple) }, error{TooSmall}, .{map(halvedFailure)}),
            fold(@as(u64, 0), add),
            forEach(store),
        });
        run(program(fromSlice(items), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (items) |value| sum +%= if (value < 10) value / 2 else value *% 3;
        out.* = sum;
    }
}

/// `lean`, not `same`: the pipeline pushes on from two places, the sub-pipe
/// and the error path, and the optimizer keeps the branch between them where
/// the loop's one expression becomes a select. Three instructions more.
export fn lean_attempt(ptr: [*]const u32, len: usize, out: *u64) void {
    attempted(exported_with_zrx, ptr[0..len], out);
}

fn capped(value: u32) error{TooLarge}!u32 {
    if (value > 1000) return error.TooLarge;
    return value;
}

/// The same with a pipe after the `attempt` that can fail. Its failure is
/// not the sub-pipe's, and telling the two apart must cost nothing.
pub fn attemptedCapped(comptime with_zrx: bool, items: []const u32, out: *u64) bool {
    if (with_zrx) {
        const total = pipe(.{
            zrx.attempt(.{ map(checked), map(triple) }, error{TooSmall}, .{map(halvedFailure)}),
            map(capped),
            fold(@as(u64, 0), add),
            forEach(store),
        });
        if (!ran(program(fromSlice(items), total), .{Result{ .out = out }})) return false;
    } else {
        var sum: u64 = 0;
        for (items) |value| {
            const counted = if (value < 10) value / 2 else value *% 3;
            if (counted > 1000) return false;
            sum +%= counted;
        }
        out.* = sum;
    }
    return true;
}

/// `lean` for the same reason, with the comparison of `capped` on both paths.
export fn lean_attempt_failing(ptr: [*]const u32, len: usize, out: *u64) bool {
    return attemptedCapped(exported_with_zrx, ptr[0..len], out);
}

// --- arithmetic (zrx.ext.math) --------------------------------------------------------------------

const math = zrx.ext.math;

/// Every transform of an unsigned item in turn, and the total in a wider type.
pub fn mathChanged(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{
            map(math.clamp(100, 100_000)),
            map(math.mod(100)),
            map(math.add(3)),
            map(math.pow(3)),
            map(math.mul(5)),
            map(math.sub(7)),
            map(math.div(2)),
            fold(@as(u64, 0), math.sum),
            forEach(store),
        });
        run(program(fromSlice(items), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (items) |value| {
            const base = std.math.clamp(value, 100, 100_000) % 100 + 3;
            sum += (base * base * base * 5 - 7) / 2;
        }
        out.* = sum;
    }
}

export fn same_math_transforms(ptr: [*]const u32, len: usize, out: *u64) void {
    mathChanged(exported_with_zrx, ptr[0..len], out);
}

const SignedResult = struct { out: *i64 };
fn storeSigned(result: SignedResult, value: i64) void {
    result.out.* = value;
}

/// The transforms that mean something else for a signed item: a division
/// that rounds toward zero, a remainder that is never negative, and `neg`.
pub fn mathSigned(comptime with_zrx: bool, items: []const i32, out: *i64) void {
    if (with_zrx) {
        const total = pipe(.{
            map(math.div(3)),
            map(math.mod(7)),
            map(math.neg),
            map(math.sub(3)),
            fold(@as(i64, 0), math.sum),
            forEach(storeSigned),
        });
        run(program(fromSlice(items), total), .{SignedResult{ .out = out }});
    } else {
        var sum: i64 = 0;
        for (items) |value| sum += -@mod(@divTrunc(value, 3), 7) - 3;
        out.* = sum;
    }
}

export fn same_math_signed(ptr: [*]const i32, len: usize, out: *i64) void {
    mathSigned(exported_with_zrx, ptr[0..len], out);
}

/// How far the items are from zero, added up: `abs` hands on the unsigned type.
pub fn mathDistance(comptime with_zrx: bool, items: []const i32, out: *u64) void {
    if (with_zrx) {
        run(program(fromSlice(items), .{ map(math.abs), fold(@as(u64, 0), math.sum), forEach(store) }), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (items) |value| sum += @abs(value);
        out.* = sum;
    }
}

/// `lean`, not `same`, though the instructions are the same: the handler
/// was a function of its own before it was inlined, and the optimizer
/// wrote the range of what it returns on the call of `llvm.abs`. The loop
/// has that call without the note, and the comparison does not look past
/// one.
export fn lean_math_abs(ptr: [*]const i32, len: usize, out: *u64) void {
    mathDistance(exported_with_zrx, ptr[0..len], out);
}

const FloatResult = struct { out: *f64 };
fn storeFloat(result: FloatResult, value: f64) void {
    result.out.* = value;
}

/// The transforms of a float: here `div` divides and rounds nothing.
pub fn mathFloats(comptime with_zrx: bool, items: []const f64, out: *f64) void {
    if (with_zrx) {
        const total = pipe(.{
            map(math.neg),
            map(math.sub(0.5)),
            map(math.div(4)),
            map(math.pow(3)),
            map(math.abs),
            map(math.clamp(0.5, 100)),
            fold(0, math.sum),
            forEach(storeFloat),
        });
        run(program(fromSlice(items), total), .{FloatResult{ .out = out }});
    } else {
        var sum: f64 = 0;
        for (items) |value| {
            const quarter = (-value - 0.5) / 4;
            sum += std.math.clamp(@abs(quarter * quarter * quarter), 0.5, 100);
        }
        out.* = sum;
    }
}

export fn same_math_floats(ptr: [*]const f64, len: usize, out: *f64) void {
    mathFloats(exported_with_zrx, ptr[0..len], out);
}

const Extent = struct { count: *usize, low: *u32, high: *u32 };

fn storeSeen(extent: Extent, value: usize) void {
    extent.count.* = value;
}
fn storeLeast(extent: Extent, value: u32) void {
    extent.low.* = value;
}
fn storeMost(extent: Extent, value: u32) void {
    extent.high.* = value;
}

/// The five reducers, each as the end of a stream: how many items, the
/// smallest, the largest, and the product and the total in a wider type.
pub fn mathReduced(comptime with_zrx: bool, items: []const u32, count: *usize, low: *u32, high: *u32, product: *u64, out: *u64) void {
    if (with_zrx) {
        const all = branch(.{
            .{ fold(0, math.count), forEach(storeSeen) },
            .{ fold(std.math.maxInt(u32), math.min), forEach(storeLeast) },
            .{ fold(0, math.max), forEach(storeMost) },
            .{ fold(@as(u64, 1), math.product), forEach(storeSecond) },
            .{ fold(@as(u64, 0), math.sum), forEach(store) },
        });
        run(program(fromSlice(items), .{all}), .{ Extent{ .count = count, .low = low, .high = high }, Second{ .out = product }, Result{ .out = out } });
    } else {
        var seen: usize = 0;
        var least: u32 = std.math.maxInt(u32);
        var most: u32 = 0;
        var multiplied: u64 = 1;
        var sum: u64 = 0;
        for (items) |value| {
            seen += 1;
            least = @min(least, value);
            most = @max(most, value);
            multiplied *= value;
            sum += value;
        }
        count.* = seen;
        low.* = least;
        high.* = most;
        product.* = multiplied;
        out.* = sum;
    }
}

export fn same_math_reducers(ptr: [*]const u32, len: usize, count: *usize, low: *u32, high: *u32, product: *u64, out: *u64) void {
    mathReduced(exported_with_zrx, ptr[0..len], count, low, high, product, out);
}

/// One reducer in its three places: the largest value of every row
/// (`reduce`), the running total of those (`scan`), and the total of the
/// running totals (`fold`).
pub fn mathPlaced(comptime with_zrx: bool, rows: []const [4]u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{
            map(zrx.reduce(0, math.max)),
            zrx.scan(@as(u64, 0), math.sum),
            fold(0, math.sum),
            forEach(store),
        });
        run(program(fromSlice(rows), total), .{Result{ .out = out }});
    } else {
        var prefix: u64 = 0;
        var sum: u64 = 0;
        for (rows) |row| {
            var most: u32 = 0;
            for (row) |value| most = @max(most, value);
            prefix += most;
            sum += prefix;
        }
        out.* = sum;
    }
}

export fn same_math_places(ptr: [*]const [4]u32, len: usize, out: *u64) void {
    mathPlaced(exported_with_zrx, ptr[0..len], out);
}

pub const Measured = math.Stats(u32);
const Measure = struct { out: *Measured };
fn storeStats(measure: Measure, stats: Measured) void {
    measure.out.* = stats;
}

/// `Stats` as the state of a `fold`: four values kept as the items pass.
pub fn mathMeasured(comptime with_zrx: bool, items: []const u32, out: *Measured) void {
    if (with_zrx) {
        run(program(fromSlice(items), .{ fold(Measured{}, Measured.add), forEach(storeStats) }), .{Measure{ .out = out }});
    } else {
        var seen: usize = 0;
        var least: u32 = std.math.maxInt(u32);
        var most: u32 = 0;
        var mean: f64 = 0;
        for (items) |value| {
            seen += 1;
            least = @min(least, value);
            most = @max(most, value);
            const of: f64 = @floatFromInt(seen);
            mean += (@as(f64, @floatFromInt(value)) - mean) / of;
        }
        out.* = .{ .count = seen, .min = least, .max = most, .mean = mean };
    }
}

export fn same_math_stats(ptr: [*]const u32, len: usize, out: *Measured) void {
    mathMeasured(exported_with_zrx, ptr[0..len], out);
}

// --- collections --------------------------------------------------------------------------------

// The operators of `zrx.ext.collections` keep their items in room of a size
// that is written with them, inside a stage. The loop by hand keeps them in
// arrays of that size on its stack and its counters in locals. Where an
// operator calls into `std` (the sort, the heap, the hash of a key), so does
// the loop, and where it walks a table of its own, the loop walks one
// written out here. With items this small the optimizer takes all of `std`'s
// code into both, so nothing is called in either.

const collections = zrx.ext.collections;

fn addOrdered(sum: u64, value: u32) u64 {
    return sum *% 31 +% value;
}

/// The last eight values, combined so that the order counts.
pub fn lastSum(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ collections.takeLast(8), fold(@as(u64, 0), addOrdered), forEach(store) });
        run(program(fromSlice(items), total), .{Result{ .out = out }});
    } else {
        // In a struct, as the stage has it: the comparison reads the type a
        // stack slot is declared with, and this is the same slot.
        var last: struct { items: [8]u32 } = undefined;
        var next: usize = 0;
        var len: usize = 0;
        for (items) |value| {
            last.items[next] = value;
            next = if (next + 1 == last.items.len) 0 else next + 1;
            if (len != last.items.len) len += 1;
        }
        var sum: u64 = 0;
        var index: usize = if (len == last.items.len) next else 0;
        for (0..len) |_| {
            sum = sum *% 31 +% last.items[index];
            index = if (index + 1 == last.items.len) 0 else index + 1;
        }
        out.* = sum;
    }
}

export fn same_take_last(ptr: [*]const u32, len: usize, out: *u64) void {
    lastSum(exported_with_zrx, ptr[0..len], out);
}

fn smallerFirst(_: void, a: u32, b: u32) bool {
    return a < b;
}

/// The values in ascending order, combined so that the order counts: of at
/// most twelve of them, and it fails with one more.
pub fn sortedSum(comptime with_zrx: bool, items: []const u32, out: *u64) bool {
    if (with_zrx) {
        const total = pipe(.{
            collections.sorted(12, collections.ascending(collections.itself)),
            fold(@as(u64, 0), addOrdered),
            forEach(store),
        });
        return ran(program(fromSlice(items), total), .{Result{ .out = out }});
    } else {
        var kept: [12]u32 = undefined;
        var len: usize = 0;
        for (items) |value| {
            if (len == kept.len) return false;
            kept[len] = value;
            len += 1;
        }
        std.mem.sort(u32, kept[0..len], {}, smallerFirst);
        var sum: u64 = 0;
        for (kept[0..len]) |value| sum = sum *% 31 +% value;
        out.* = sum;
        return true;
    }
}

/// `lean`, not `same`: one instruction apart, inside `std`'s sort, where the
/// optimizer counts from zero in one variant and from one in the other.
export fn lean_sorted(ptr: [*]const u32, len: usize, out: *u64) bool {
    return sortedSum(exported_with_zrx, ptr[0..len], out);
}

/// `top(4, ...)` numbers arrivals in a `u16` and numbers what it keeps again
/// when the numbers run out; so does the loop.
const Arrival = struct { item: u32, at: u16 };

fn largerFirst(_: void, a: Arrival, b: Arrival) bool {
    if (b.item < a.item) return true;
    if (a.item < b.item) return false;
    return a.at < b.at;
}
fn smallestAtRoot(_: void, a: Arrival, b: Arrival) std.math.Order {
    return if (largerFirst({}, b, a)) .lt else .gt;
}

const TopHeap = std.PriorityQueue(Arrival, void, smallestAtRoot);

fn inOrder(kept: []Arrival) void {
    var heap: TopHeap = .{ .items = kept, .cap = 4, .context = {} };
    while (heap.pop()) |entry| kept[heap.items.len] = entry;
}

/// The four largest values, largest first, combined so that the order counts.
pub fn topSum(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{
            collections.top(4, collections.descending(collections.itself)),
            fold(@as(u64, 0), addOrdered),
            forEach(store),
        });
        run(program(fromSlice(items), total), .{Result{ .out = out }});
    } else {
        var kept: [4]Arrival = undefined;
        var len: usize = 0;
        var arrived: u16 = 0;
        for (items) |value| {
            if (arrived == std.math.maxInt(u16)) {
                inOrder(kept[0..len]);
                for (kept[0..len], 0..) |*entry, at| entry.at = @intCast(at);
                std.mem.reverse(Arrival, kept[0..len]);
                arrived = @intCast(len);
            }
            var heap: TopHeap = .{ .items = kept[0..len], .cap = kept.len, .context = {} };
            const at = arrived;
            arrived += 1;
            if (len == kept.len) {
                if (!(kept[0].item < value)) continue;
                _ = heap.pop();
            } else {
                len += 1;
            }
            heap.push(.failing, .{ .item = value, .at = at }) catch unreachable;
        }
        inOrder(kept[0..len]);
        var sum: u64 = 0;
        for (kept[0..len]) |entry| sum = sum *% 31 +% entry.item;
        out.* = sum;
    }
}

/// `lean`, not `same`: the optimizer lays out the sifting of `std`'s heap
/// differently in the two, and the pipeline is the shorter one.
export fn lean_top(ptr: [*]const u32, len: usize, out: *u64) void {
    topSum(exported_with_zrx, ptr[0..len], out);
}

fn hashOf(value: u32) u32 {
    return std.array_hash_map.AutoContext(u32).hash(.{}, value);
}

/// The sum of the values, each counted the first time it comes: of at most
/// twelve different ones, and it fails with one more.
pub fn distinctSum(comptime with_zrx: bool, items: []const u32, out: *u64) bool {
    if (with_zrx) {
        const total = pipe(.{ collections.distinct(12, collections.itself), fold(@as(u64, 0), add), forEach(store) });
        return ran(program(fromSlice(items), total), .{Result{ .out = out }});
    } else {
        var keys: [12]u32 = undefined;
        var places: [32]u8 = @splat(0);
        var len: usize = 0;
        var sum: u64 = 0;
        for (items) |value| {
            var place: usize = hashOf(value) & (places.len - 1);
            const seen = while (true) : (place = (place + 1) & (places.len - 1)) {
                const number = places[place];
                if (number == 0) break false;
                if (keys[number - 1] == value) break true;
            };
            if (seen) continue;
            if (len == keys.len) return false;
            keys[len] = value;
            places[place] = @intCast(len + 1);
            len += 1;
            sum +%= value;
        }
        out.* = sum;
        return true;
    }
}

/// `lean`, not `same`: the keys and the places of the stage are one stack
/// slot, and two arrays by hand; the walk and what follows it are the same.
export fn lean_distinct(ptr: [*]const u32, len: usize, out: *u64) bool {
    return distinctSum(exported_with_zrx, ptr[0..len], out);
}

fn lowBits(value: u32) u32 {
    return value & 7;
}
fn weighGroup(group: zrx.Tagged(u32, u64)) u64 {
    return group.item *% (group.source +% 1);
}
fn addWideOrdered(sum: u64, value: u64) u64 {
    return sum *% 31 +% value;
}

/// Increment each value and sum by the original low bits. Combine in the order
/// the groups were first seen: of at most six groups, and it fails with
/// one more.
pub fn groupedSum(comptime with_zrx: bool, items: []const u32, out: *u64) bool {
    if (with_zrx) {
        const contribution = zrx.compose(.{ .{ collections.itself, increment }, add });
        const total = pipe(.{
            collections.foldBy(6, lowBits, 0, contribution),
            map(weighGroup),
            fold(@as(u64, 0), addWideOrdered),
            forEach(store),
        });
        return ran(program(fromSlice(items), total), .{Result{ .out = out }});
    } else {
        var keys: [6]u32 = undefined;
        var sums: [6]u64 = undefined;
        var places: [16]u8 = @splat(0);
        var len: usize = 0;
        for (items) |value| {
            const key = value & 7;
            var place: usize = hashOf(key) & (places.len - 1);
            const found: ?usize = while (true) : (place = (place + 1) & (places.len - 1)) {
                const number = places[place];
                if (number == 0) break null;
                if (keys[number - 1] == key) break number - 1;
            };
            if (found) |index| {
                sums[index] +%= value +% 1;
                continue;
            }
            if (len == keys.len) return false;
            keys[len] = key;
            sums[len] = value +% 1;
            places[place] = @intCast(len + 1);
            len += 1;
        }
        var sum: u64 = 0;
        for (keys[0..len], sums[0..len]) |key, group| sum = sum *% 31 +% group *% (key +% 1);
        out.* = sum;
        return true;
    }
}

/// `lean` for the same reason, with the states as a third array by hand.
export fn lean_fold_by(ptr: [*]const u32, len: usize, out: *u64) bool {
    return groupedSum(exported_with_zrx, ptr[0..len], out);
}

// --- digests and the text of bytes (zrx.ext.bytes) ------------------------------------------------

const digest = zrx.ext.bytes.digest;
const hex = zrx.ext.bytes.hex;
const base64 = zrx.ext.bytes.base64;

const Sha256 = std.crypto.hash.sha2.Sha256;
const Sha256Of = digest(Sha256.init(.{}));
const Crc32Of = digest(std.hash.Crc32.init());

const Digest = struct { out: *[Sha256.digest_length]u8 };
const Checksum = struct { out: *u32 };

fn storeDigest(result: Digest, value: [Sha256.digest_length]u8) void {
    result.out.* = value;
}
fn storeChecksum(result: Checksum, value: u32) void {
    result.out.* = value;
}

/// The CRC-32 of the texts, one after the other: a digest as a `fold`, then
/// finished. The state of this hasher is a number, and stays in a register.
pub fn checksummed(comptime with_zrx: bool, texts: []const Text, out: *u32) void {
    if (with_zrx) {
        const crc32 = pipe(.{ map(bytes), fold(Crc32Of{}, Crc32Of.update), map(Crc32Of.final), forEach(storeChecksum) });
        run(program(fromSlice(texts), crc32), .{Checksum{ .out = out }});
    } else {
        var hasher = std.hash.Crc32.init();
        for (texts) |text| hasher.update(bytes(text));
        out.* = hasher.final();
    }
}

export fn same_checksum(ptr: [*]const Text, len: usize, out: *u32) void {
    checksummed(exported_with_zrx, ptr[0..len], out);
}

/// Their SHA-256: a hasher that holds a block of bytes it has yet to hash.
pub fn digested(comptime with_zrx: bool, texts: []const Text, out: *[Sha256.digest_length]u8) void {
    if (with_zrx) {
        const sha256 = pipe(.{ map(bytes), fold(Sha256Of{}, Sha256Of.update), map(Sha256Of.final), forEach(storeDigest) });
        run(program(fromSlice(texts), sha256), .{Digest{ .out = out }});
    } else {
        var hasher = Sha256.init(.{});
        for (texts) |text| {
            var next = hasher;
            next.update(bytes(text));
            hasher = next;
        }
        out.* = hasher.finalResult();
    }
}

/// The loop by hand copies the hasher before it feeds it and back after,
/// which nobody would write. A reducer is given its state as a value and
/// returns one, and for a state that holds its bytes the optimizer does
/// not take the two copies out: two `memcpy` of the 112 bytes of the
/// hasher for each piece. They are in both loops so that what is compared
/// is everything else. Without them the loop by hand has 103 instructions
/// on aarch64 where this has 107, and no copy.
export fn same_digest(ptr: [*]const Text, len: usize, out: *[Sha256.digest_length]u8) void {
    digested(exported_with_zrx, ptr[0..len], out);
}

/// Four bytes as a caller outside Zig hands them over.
pub const Word = extern struct { bytes: [4]u8 };

fn wordBytes(word: Word) [4]u8 {
    return word.bytes;
}
fn addText(sum: u64, text: [8]u8) u64 {
    var next = sum;
    for (text) |c| next = next *% 31 +% c;
    return next;
}

/// The hexadecimal digits of every word, folded one by one: `hex` of an array.
pub fn hexed(comptime with_zrx: bool, words: []const Word, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ map(wordBytes), map(hex(.lower)), fold(@as(u64, 0), addText), forEach(store) });
        run(program(fromSlice(words), total), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (words) |word| {
            const text = std.fmt.bytesToHex(word.bytes, .lower);
            for (text) |c| sum = sum *% 31 +% c;
        }
        out.* = sum;
    }
}

/// `lean`, not `same`: the loop by hand has its eight digits put into one
/// number and taken apart again, where the pipeline hands each on as it is
/// made; the pipeline comes out shorter.
export fn lean_hex(ptr: [*]const Word, len: usize, out: *u64) void {
    hexed(exported_with_zrx, ptr[0..len], out);
}

/// The same in Base64, whose text for four bytes is as long.
pub fn base64ed(comptime with_zrx: bool, words: []const Word, out: *u64) void {
    if (with_zrx) {
        const total = pipe(.{ map(wordBytes), map(base64(std.base64.standard)), fold(@as(u64, 0), addText), forEach(store) });
        run(program(fromSlice(words), total), .{Result{ .out = out }});
    } else {
        const codecs = std.base64.standard;
        var sum: u64 = 0;
        for (words) |word| {
            var text: [8]u8 = undefined;
            _ = codecs.Encoder.encode(&text, &word.bytes);
            for (text) |c| sum = sum *% 31 +% c;
        }
        out.* = sum;
    }
}

export fn same_base64(ptr: [*]const Word, len: usize, out: *u64) void {
    base64ed(exported_with_zrx, ptr[0..len], out);
}
