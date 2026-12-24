//! Zero-overhead fixtures.
//!
//! Every case is written twice: as a pipe and as the loop one would write by
//! hand. The build compiles this file once per variant in ReleaseFast and
//! `tools/same_code.zig` compares the optimized code of each exported
//! function: `same_*` must be the same instructions, `lean_*` must be free
//! of calls and extra memory traffic. `behavior.zig` runs both variants of
//! every case and requires equal results.
const z = @import("zrx");

comptime {
    // An error is given its number when the compiler first meets it, and
    // the two variants do not meet them in the same order.
    for (.{error.TooLarge}) |err| _ = @intFromError(err);
}

/// Which variant the exported functions are compiled as.
const exported_with_zrx = @import("variant").with_zrx;

const Scale = struct { by: u32 };
const Result = struct { out: *u64 };

fn scale(factor: Scale, value: u32) u32 {
    return value *% factor.by;
}
fn isLarge(value: u32) bool {
    return value >= 6;
}
fn isEven(value: u32) bool {
    return value % 2 == 0;
}
fn triple(value: u32) u32 {
    return value *% 3;
}
fn increment(value: u32) u32 {
    return value +% 1;
}
fn add(sum: u64, value: u32) u64 {
    return sum +% value;
}
fn addWide(sum: u64, value: u64) u64 {
    return sum +% value;
}
fn store(result: Result, value: u64) void {
    result.out.* = value;
}
fn accumulate(result: Result, value: u64) void {
    result.out.* +%= value;
}
fn checked(value: u32) error{TooLarge}!u32 {
    if (value > 1000) return error.TooLarge;
    return value;
}

/// A pipe of handlers that cannot fail has nothing to fail with: with
/// anything left, this would not compile.
fn run(comptime p: z.Pipe, source: anytype, deps: anytype) void {
    p.run(source, deps) catch |err| switch (err) {};
}

// --- injected map, filter, fold ---------------------------------------------

pub fn sumScaled(comptime with_zrx: bool, items: []const u32, by: u32, out: *u64) void {
    if (with_zrx) {
        const total = z.pipe(.{
            z.map(scale),
            z.filter(isLarge),
            z.fold(@as(u64, 0), add),
            z.forEach(store),
        });
        run(total, z.fromSlice(items), .{ Scale{ .by = by }, Result{ .out = out } });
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

// --- a seed that is known only when the pipe runs ---------------------------

fn output(ptr: *u64) Result {
    return .{ .out = ptr };
}

const seededTotal = z.fold(u64, add);

pub fn seeded(comptime with_zrx: bool, items: []const u32, seed: u64, out: *u64) void {
    if (with_zrx) {
        const total = z.pipe(.{
            seededTotal,
            z.forEach(store),
        });
        run(total, z.fromSlice(items), .{ seed, out, z.resource(Result, output, null) });
    } else {
        var sum: u64 = seed;
        for (items) |value| sum +%= value;
        out.* = sum;
    }
}

export fn same_seeded(ptr: [*]const u32, len: usize, seed: u64, out: *u64) void {
    seeded(exported_with_zrx, ptr[0..len], seed, out);
}

// --- pipes in pipes ---------------------------------------------------------

pub fn nested(comptime with_zrx: bool, items: []const u32, by: u32, out: *u64) void {
    if (with_zrx) {
        const scaled = z.pipe(.{z.map(scale)});
        const even = z.pipe(.{ scaled, z.pipe(.{z.filter(isEven)}) });
        const total = z.pipe(.{ even, .{ z.fold(@as(u64, 0), add), z.forEach(store) } });
        run(total, z.fromSlice(items), .{ Scale{ .by = by }, Result{ .out = out } });
    } else {
        var sum: u64 = 0;
        for (items) |value| {
            const scaled = value *% by;
            if (scaled % 2 == 0) sum +%= scaled;
        }
        out.* = sum;
    }
}

export fn same_nested(ptr: [*]const u32, len: usize, by: u32, out: *u64) void {
    nested(exported_with_zrx, ptr[0..len], by, out);
}

// --- tap and scan into a sink -----------------------------------------------

const Seen = struct { count: *u64 };
fn note(seen: Seen, _: u32) void {
    seen.count.* +%= 1;
}

pub fn running(comptime with_zrx: bool, items: []const u32, count: *u64, out: *u64) void {
    if (with_zrx) {
        const totals = z.pipe(.{
            z.tap(note),
            z.scan(@as(u64, 0), add),
            z.forEach(accumulate),
        });
        run(totals, z.fromSlice(items), .{ Seen{ .count = count }, Result{ .out = out } });
    } else {
        var sum: u64 = 0;
        for (items) |value| {
            count.* +%= 1;
            sum +%= value;
            out.* +%= sum;
        }
    }
}

export fn same_running(ptr: [*]const u32, len: usize, count: *u64, out: *u64) void {
    running(exported_with_zrx, ptr[0..len], count, out);
}

// --- route with cases that rejoin -------------------------------------------

pub fn routed(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const total = z.pipe(.{
            z.route(.{
                z.when(isEven, .{z.map(triple)}),
                z.otherwise(.{z.map(increment)}),
            }),
            z.fold(@as(u64, 0), add),
            z.forEach(store),
        });
        run(total, z.fromSlice(items), .{Result{ .out = out }});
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

// Each path stops independently, even when more items match it.
pub fn routedTake(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    const limit = 3;
    if (with_zrx) {
        const total = z.pipe(.{
            z.route(.{
                z.when(isEven, .{ z.take(limit), z.map(triple) }),
                z.otherwise(.{ z.take(limit), z.map(increment) }),
            }),
            z.fold(@as(u64, 0), add),
            z.forEach(store),
        });
        run(total, z.fromSlice(items), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        var even: usize = limit;
        var odd: usize = limit;
        for (items) |value| {
            if (isEven(value)) {
                if (even > 0) {
                    sum +%= triple(value);
                    even -= 1;
                }
            } else if (odd > 0) {
                sum +%= increment(value);
                odd -= 1;
            }
            if (even + odd == 0) break;
        }
        out.* = sum;
    }
}

export fn lean_routed_take(ptr: [*]const u32, len: usize, out: *u64) void {
    routedTake(exported_with_zrx, ptr[0..len], out);
}

// A wider route used to leave a call inside the item loop because the
// compiler shared the same push with automatic completion.
pub fn wideRoute(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    const Case = struct {
        fn zero(x: u32) bool {
            return x & 3 == 0;
        }
        fn one(x: u32) bool {
            return x & 3 == 1;
        }
        fn two(x: u32) bool {
            return x & 3 == 2;
        }
    };
    if (with_zrx) {
        const total = z.pipe(.{
            z.route(.{
                z.when(Case.zero, z.map(increment)),
                z.when(Case.one, z.map(triple)),
                z.when(Case.two, z.map(scale)),
                z.otherwise(.{ z.map(increment), z.map(triple) }),
            }),
            z.fold(@as(u64, 0), add),
            z.forEach(store),
        });
        run(total, z.fromSlice(items), .{ Scale{ .by = 7 }, Result{ .out = out } });
    } else {
        var sum: u64 = 0;
        for (items) |x| {
            sum +%= switch (x & 3) {
                0 => increment(x),
                1 => triple(x),
                2 => x *% 7,
                else => triple(increment(x)),
            };
        }
        out.* = sum;
    }
}

export fn lean_wide_route(ptr: [*]const u32, len: usize, out: *u64) void {
    wideRoute(exported_with_zrx, ptr[0..len], out);
}

// --- branch whose paths rejoin ----------------------------------------------

pub fn branched(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const total = z.pipe(.{
            z.branch(.{
                z.map(triple),
                z.filter(isEven),
            }),
            z.fold(@as(u64, 0), add),
            z.forEach(store),
        });
        run(total, z.fromSlice(items), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (items) |value| {
            sum +%= value *% 3;
            if (value % 2 == 0) sum +%= value;
        }
        out.* = sum;
    }
}

export fn same_branch(ptr: [*]const u32, len: usize, out: *u64) void {
    branched(exported_with_zrx, ptr[0..len], out);
}

// --- branch whose paths each fold, joined by a fold -------------------------

pub fn branchedFolds(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const evens = z.pipe(.{ z.filter(isEven), z.fold(@as(u64, 0), add) });
        const larges = z.pipe(.{ z.filter(isLarge), z.fold(@as(u64, 0), add) });
        const total = z.pipe(.{
            z.branch(.{ evens, larges }),
            z.fold(@as(u64, 0), addWide),
            z.forEach(store),
        });
        run(total, z.fromSlice(items), .{Result{ .out = out }});
    } else {
        var evens: u64 = 0;
        var larges: u64 = 0;
        for (items) |value| {
            if (value % 2 == 0) evens +%= value;
            if (value >= 6) larges +%= value;
        }
        out.* = evens +% larges;
    }
}

// `lean`: the paths keep their sums apart and the join adds them at the end,
// where the loop by hand adds two locals. Measured: 24 instructions against
// 23 on aarch64, 64 against 61 on x86-64.
export fn lean_branch_folds(ptr: [*]const u32, len: usize, out: *u64) void {
    branchedFolds(exported_with_zrx, ptr[0..len], out);
}

// --- early stop -------------------------------------------------------------

pub fn firstLarge(comptime with_zrx: bool, items: []const u32, comptime limit: usize, out: *u64) void {
    if (with_zrx) {
        const total = z.pipe(.{
            z.filter(isLarge),
            z.take(limit),
            z.fold(@as(u64, 0), add),
            z.forEach(store),
        });
        run(total, z.fromSlice(items), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        var left = limit;
        for (items) |value| {
            if (left == 0) break;
            if (value < 6) continue;
            sum +%= value;
            left -= 1;
            if (left == 0) break;
        }
        out.* = sum;
    }
}

// The filter runs before take, so only matching items reach the counter.
// The hand loop checks the count on every item.
export fn lean_take(ptr: [*]const u32, len: usize, out: *u64) void {
    firstLarge(exported_with_zrx, ptr[0..len], 5, out);
}

pub fn afterSmall(comptime with_zrx: bool, items: []const u32, comptime count: usize, out: *u64) void {
    if (with_zrx) {
        const total = z.pipe(.{
            z.skip(count),
            z.takeWhile(isLarge),
            z.fold(@as(u64, 0), add),
            z.forEach(store),
        });
        run(total, z.fromSlice(items), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (items[@min(items.len, count)..]) |value| {
            if (value < 6) break;
            sum +%= value;
        }
        out.* = sum;
    }
}

// A leading skip should start at the first retained slice element.
export fn lean_skip_take_while(ptr: [*]const u32, len: usize, out: *u64) void {
    afterSmall(exported_with_zrx, ptr[0..len], 5, out);
}

// --- many items for one -----------------------------------------------------

pub fn flattened(comptime with_zrx: bool, rows: []const []const u32, out: *u64) void {
    if (with_zrx) {
        const total = z.pipe(.{
            z.flatten(),
            z.fold(@as(u64, 0), add),
            z.forEach(store),
        });
        run(total, z.fromSlice(rows), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (rows) |row| {
            for (row) |value| sum +%= value;
        }
        out.* = sum;
    }
}

export fn same_flatten(ptr: [*]const []const u32, len: usize, out: *u64) void {
    flattened(exported_with_zrx, ptr[0..len], out);
}

// A step can skip its input or create a row by value. Nothing should need
// to store the row between the step and the flatten that consumes it.
fn evenRow(_: *void, value: u32, _: anytype) ?[3]u32 {
    if (!isEven(value)) return null;
    return .{ value, increment(value), triple(value) };
}

pub fn stepArrays(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const total = z.pipe(.{
            z.Pipe.step(.{ .step = evenRow }),
            z.flatten(),
            z.fold(@as(u64, 0), add),
            z.forEach(store),
        });
        run(total, z.fromSlice(items), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (items) |value| {
            if (value % 2 != 0) continue;
            sum +%= value;
            sum +%= value +% 1;
            sum +%= value *% 3;
        }
        out.* = sum;
    }
}

export fn same_step_arrays(ptr: [*]const u32, len: usize, out: *u64) void {
    stepArrays(exported_with_zrx, ptr[0..len], out);
}

// A typed sink stops at the first failed item. The caller reads the result.
const Checked = struct {
    sum: u64 = 0,
    failed: bool = false,
    fn stopped(s: *const Checked) bool {
        return s.failed;
    }
    fn push(s: *Checked, input: z.Step(error{TooLarge}!u32), env: anytype, _: anytype) void {
        switch (input) {
            .item => |v| s.sum +%= v catch {
                s.failed = true;
                env.get(*bool).* = true;
                return;
            },
            .end => env.get(Result).out.* = s.sum,
        }
    }
};
pub fn sumChecked(comptime with_zrx: bool, items: []const u32, out: *u64) error{TooLarge}!void {
    if (with_zrx) {
        var failed = false;
        const sink: z.Pipe = .init(.{ .state = Checked{}, .stopped = Checked.stopped, .output = void, .push = Checked.push });
        const total = z.pipe(.{ z.map(checked), sink });
        try total.run(z.fromSlice(items), .{ Result{ .out = out }, &failed });
        if (failed) return error.TooLarge;
    } else {
        var sum: u64 = 0;
        // The success branch comes first to match the direction of the
        // optimized comparison. Both forms generate equivalent machine code.
        for (items) |value| {
            if (value <= 1000) sum +%= value else return error.TooLarge;
        }
        out.* = sum;
    }
}

export fn same_fallible(ptr: [*]const u32, len: usize, out: *u64) bool {
    sumChecked(exported_with_zrx, ptr[0..len], out) catch return false;
    return true;
}

// Labels may change type, even on a pipe with runtime dependencies. All of
// them should disappear before the loop is generated.
pub fn annotated(comptime with_zrx: bool, items: []const u32, seed: u64, out: *u64) void {
    if (with_zrx) {
        const total = z.pipe(.{
            z.filter(isEven).withMetadata("predicate", "even"),
            z.map(triple).withMetadata("factor", @as(u32, 3)),
            seededTotal.withMetadata("name", "total"),
            z.forEach(store),
        })
            .withMetadata("revision", "draft")
            .withMetadata("revision", 2);
        run(total, z.fromSlice(items), .{ seed, Result{ .out = out } });
    } else {
        var sum = seed;
        for (items) |value| {
            if (value % 2 == 0) sum +%= value *% 3;
        }
        out.* = sum;
    }
}

export fn same_annotated(ptr: [*]const u32, len: usize, seed: u64, out: *u64) void {
    annotated(exported_with_zrx, ptr[0..len], seed, out);
}

// Runtime seeds are dependencies. Read the seed once before the loop.
const Total = struct {
    fn push(sum: *u32, input: z.Step(u32), _: anytype, out: anytype) void {
        if (input == .item) {
            sum.* +%= input.item;
            return;
        }
        out.push(.{ .item = sum.* });
        if (!out.stopped()) out.push(.end);
    }
};

fn storeSmall(result: Result, item: u32) void {
    result.out.* = item;
}

pub fn custom(comptime with_zrx: bool, items: []const u32, seed: u32, out: *u64) void {
    if (with_zrx) {
        const total: z.Pipe = .init(.{ .state = u32, .push = Total.push });
        run(z.pipe(.{ total, z.forEach(storeSmall) }), z.fromSlice(items), .{ seed, Result{ .out = out } });
    } else {
        var sum = seed;
        for (items) |item| sum +%= item;
        out.* = sum;
    }
}

export fn same_custom(ptr: [*]const u32, len: usize, seed: u32, out: *u64) void {
    custom(exported_with_zrx, ptr[0..len], seed, out);
}

// Recover in the stream and keep processing after a bad item.
fn recover(item: error{TooLarge}!u32) u32 {
    return item catch 0;
}

pub fn sumRecovered(comptime with_zrx: bool, items: []const u32, out: *u64) void {
    if (with_zrx) {
        const total = z.pipe(.{ z.map(checked), z.map(recover), z.fold(@as(u64, 0), add), z.forEach(store) });
        run(total, z.fromSlice(items), .{Result{ .out = out }});
    } else {
        var sum: u64 = 0;
        for (items) |value| sum +%= if (value <= 1000) value else 0;
        out.* = sum;
    }
}

export fn same_recovered(ptr: [*]const u32, len: usize, out: *u64) void {
    sumRecovered(exported_with_zrx, ptr[0..len], out);
}
