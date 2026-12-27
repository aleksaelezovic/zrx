//! The build compares exported functions with their handwritten equivalents.
//! The behavior tests also call both implementations on the same inputs.
const internal = @import("zrx_test");
const z = internal.zrx;
const with_zrx = @import("variant").with_zrx;

fn triple(x: u32) u32 {
    return x *% 3;
}

fn even(x: u32) bool {
    return x & 1 == 0;
}

fn add(acc: u64, x: u32) u64 {
    return acc +% x;
}

var result: u64 = 0;
fn store(x: u64) void {
    result = x;
}

const transformed = z.pipe(.{ z.map(triple), z.filter(even) });
const total = z.pipe(.{ z.fold(0, add), z.forEach(store) });

pub fn mapFilter(comptime library: bool, items: []const u32) u64 {
    if (library) {
        internal.run(z.pipe(.{ transformed, total }), z.fromSlice(items)) catch unreachable;
        return result;
    }
    var sum: u64 = 0;
    for (items) |x| {
        const y = triple(x);
        if (even(y)) sum = add(sum, y);
    }
    return sum;
}

export fn same_map_filter(ptr: [*]const u32, len: usize) u64 {
    return mapFilter(with_zrx, ptr[0..len]);
}

fn halfEven(x: u32) ?u32 {
    return if (even(x)) x / 2 else null;
}

// Compare the same optional-returning callback on both sides. Zig can
// materialize its optional in memory even when called from a plain loop.
pub fn mappedValues(comptime library: bool, items: []const u32) u64 {
    if (library) {
        z.run(z.pipe(.{ z.filterMap(halfEven), total }), z.fromSlice(items)) catch unreachable;
        return result;
    }
    var sum: u64 = 0;
    for (items) |x| sum +%= halfEven(x) orelse continue;
    return sum;
}

export fn same_filter_map(ptr: [*]const u32, len: usize) u64 {
    return mappedValues(with_zrx, ptr[0..len]);
}

fn digit(x: u32) ?u32 {
    if (x < '0' or x > '9') return null;
    return x - '0';
}

// Also compare to a direct loop with no optional or callback.
pub fn firstDigits(comptime library: bool, items: []const u32) u64 {
    if (library) {
        const p = z.pipe(.{ z.filterMap(digit), z.take(3), total });
        z.run(p, z.fromSlice(items)) catch unreachable;
        return result;
    }
    var sum: u64 = 0;
    var left: usize = 3;
    for (items) |x| {
        if (x < '0' or x > '9') continue;
        sum +%= x - '0';
        left -= 1;
        if (left == 0) break;
    }
    return sum;
}

// LLVM can reuse the subtraction for both the digit check and the value.
export fn lean_filter_map_take(ptr: [*]const u32, len: usize) u64 {
    return firstDigits(with_zrx, ptr[0..len]);
}

fn checkedHalf(x: u32) error{Invalid}!?u32 {
    if (x == 0xffffffff) return error.Invalid;
    return halfEven(x);
}

fn recover(x: error{Invalid}!u32) u32 {
    return x catch 7;
}

pub fn mappedErrors(comptime library: bool, items: []const u32) u64 {
    if (library) {
        const p = z.pipe(.{ z.filterMap(checkedHalf), z.map(recover), total });
        z.run(p, z.fromSlice(items)) catch unreachable;
        return result;
    }
    var sum: u64 = 0;
    for (items) |x| {
        const value: error{Invalid}!u32 = if (checkedHalf(x)) |maybe| maybe orelse continue else |err| err;
        sum +%= recover(value);
    }
    return sum;
}

export fn same_filter_map_error(ptr: [*]const u32, len: usize) u64 {
    return mappedErrors(with_zrx, ptr[0..len]);
}

pub fn concatenated(comptime library: bool, items: []const u32, end: u32) u64 {
    if (library) {
        const input = z.concat(.{ z.fromValue(@as(u32, 7)), z.fromSlice(items), z.range(u32, 0, end) });
        z.run(total, input) catch unreachable;
        return result;
    }
    var sum: u64 = 7;
    for (items) |x| sum = add(sum, x);
    var i: u32 = 0;
    while (i < end) : (i += 1) sum = add(sum, i);
    return sum;
}

// LLVM reduces the range sum to arithmetic, sometimes at a different width.
export fn lean_concat_range(ptr: [*]const u32, len: usize, end: u32) u64 {
    return concatenated(with_zrx, ptr[0..len], end);
}

pub fn iterated(comptime library: bool, items: []const u32) u64 {
    const Cursor = struct {
        slice: []const u32,
        pub fn next(self: *@This()) ?u32 {
            if (self.slice.len == 0) return null;
            defer self.slice = self.slice[1..];
            return self.slice[0];
        }
    };
    var it = Cursor{ .slice = items };
    if (library) {
        const input = z.concat(.{ z.fromValue(@as(u32, 7)), z.fromIterator(&it) });
        z.run(total, input) catch unreachable;
        return result;
    }
    var sum: u64 = 7;
    while (it.next()) |x| sum = add(sum, x);
    return sum;
}

export fn same_concat_iterator(ptr: [*]const u32, len: usize) u64 {
    return iterated(with_zrx, ptr[0..len]);
}

pub fn first(comptime library: bool, items: []const u32, comptime limit: usize) u64 {
    if (library) {
        internal.run(z.pipe(.{ transformed, z.take(limit), total }), z.fromSlice(items)) catch unreachable;
        return result;
    }
    var sum: u64 = 0;
    var remaining: usize = limit;
    for (items) |x| {
        const y = triple(x);
        if (!even(y)) continue;
        if (remaining == 0) break;
        sum = add(sum, y);
        remaining -= 1;
        if (remaining == 0) break;
    }
    return sum;
}

export fn same_take(ptr: [*]const u32, len: usize) u64 {
    return first(with_zrx, ptr[0..len], 2);
}

pub fn skipped(comptime library: bool, items: []const u32, comptime count: usize) u64 {
    if (library) {
        z.run(z.pipe(.{ z.filter(even), z.skip(count), total }), z.fromSlice(items)) catch unreachable;
        return result;
    }
    var remaining: usize = count;
    var sum: u64 = 0;
    for (items) |x| {
        if (!even(x)) continue;
        const skipping = remaining != 0;
        remaining -|= 1;
        if (skipping) continue;
        sum = add(sum, x);
    }
    return sum;
}

export fn same_filtered_skip(ptr: [*]const u32, len: usize) u64 {
    return skipped(with_zrx, ptr[0..len], 3);
}

pub fn prefix(comptime library: bool, items: []const u32, comptime count: usize) u64 {
    if (library) {
        z.run(z.pipe(.{ z.skip(count), z.takeWhile(even), total }), z.fromSlice(items)) catch unreachable;
        return result;
    }
    var sum: u64 = 0;
    for (items[@min(items.len, count)..]) |x| {
        if (!even(x)) break;
        sum = add(sum, x);
    }
    return sum;
}

// The loop can slice directly. The general push operator counts down in registers.
export fn lean_skip_take_while(ptr: [*]const u32, len: usize) u64 {
    return prefix(with_zrx, ptr[0..len], 5);
}

pub fn manual(comptime library: bool, items: []const u32) u64 {
    if (!library) return first(false, items, 3);

    const p = z.pipe(.{ transformed, z.take(3), total });
    var stream: p.Stream(u32) = .empty;
    var root = stream.init() catch unreachable;
    for (items) |item| {
        if (root.push(item) == .done) break;
    }
    root.deinit();
    return result;
}

export fn same_manual(ptr: [*]const u32, len: usize) u64 {
    return manual(with_zrx, ptr[0..len]);
}

pub fn flattened(comptime library: bool, rows: anytype) u64 {
    if (library) {
        internal.run(z.pipe(.{ z.flatten(), total }), z.fromSlice(rows)) catch unreachable;
        return result;
    }
    var sum: u64 = 0;
    for (rows) |row| {
        for (row) |x| sum = add(sum, x);
    }
    return sum;
}

export fn same_flatten(ptr: [*]const [3]u32, len: usize) u64 {
    return flattened(with_zrx, ptr[0..len]);
}

export fn same_slices(ptr: [*]const []const u32, len: usize) u64 {
    return flattened(with_zrx, ptr[0..len]);
}

fn makeRow(value: u32) [3]u32 {
    return .{ value, value +% 1, triple(value) };
}

pub fn arrays(comptime library: bool, items: []const u32) u64 {
    if (library) {
        internal.run(z.pipe(.{ z.filter(even), z.map(makeRow), z.flatten(), total }), z.fromSlice(items)) catch unreachable;
        return result;
    }
    var sum: u64 = 0;
    for (items) |value| {
        if (!even(value)) continue;
        sum +%= value;
        sum +%= value +% 1;
        sum +%= triple(value);
    }
    return sum;
}

export fn same_arrays(ptr: [*]const u32, len: usize) u64 {
    return arrays(with_zrx, ptr[0..len]);
}

fn addWide(acc: u64, x: u64) u64 {
    return acc +% x;
}

pub fn scanned(comptime library: bool, items: []const u32) u64 {
    if (library) {
        const p = z.pipe(.{ z.scan(7, add), z.fold(0, addWide), z.forEach(store) });
        z.run(p, z.fromSlice(items)) catch unreachable;
        return result;
    }
    var running: u64 = 7;
    var sum: u64 = 0;
    for (items) |x| {
        running = add(running, x);
        sum +%= running;
    }
    return sum;
}

export fn same_scan_fold(ptr: [*]const u32, len: usize) u64 {
    return scanned(with_zrx, ptr[0..len]);
}

// The first fold's flush closes take. The second fold still has to flush.
pub fn flushed(comptime library: bool, items: []const u32) u64 {
    if (library) {
        // Keep the child as a separate sequence through normalization.
        const child = z.provide(.{ z.fold(7, add), z.take(1) }, .{});
        internal.run(z.pipe(.{ child, z.fold(10, addWide), z.forEach(store) }), z.fromSlice(items)) catch unreachable;
        return result;
    }
    var sum: u64 = 7;
    for (items) |value| sum = add(sum, value);
    return sum +% 10;
}

export fn same_flush(ptr: [*]const u32, len: usize) u64 {
    return flushed(with_zrx, ptr[0..len]);
}

pub const di = @import("di.zig");

comptime {
    _ = di;
}
