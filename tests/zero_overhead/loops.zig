//! The build compares exported functions with their handwritten equivalents.
//! The behavior tests also call both implementations on the same inputs.
const std = @import("std");
const z = @import("zrx");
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

const stages = @import("stages.zig");

fn run(Pipeline: type, items: anytype) u64 {
    var out: u64 = 0;
    z.pipe(.{ z.flatten(), Pipeline }).once(.{&out}, items);
    return out;
}

const present = z.stream(struct {
    const Self = @This();
    pub const Output = u32;
    pub fn push(_: *Self, maybe: ?u32, dest: anytype) z.Flow {
        return dest.push(maybe orelse return .more);
    }
});

const checked = z.stream(struct {
    const Self = @This();
    pub const Output = error{Invalid}!u32;
    pub fn push(_: *Self, result: error{Invalid}!?u32, dest: anytype) z.Flow {
        const maybe = result catch |err| return dest.push(err);
        return dest.push(maybe orelse return .more);
    }
});

const whileEven = z.stream(struct {
    const Self = @This();
    pub const Output = u32;
    stopped: bool = false,
    pub fn push(self: *Self, x: u32, dest: anytype) z.Flow {
        if (self.stopped or !even(x)) {
            self.stopped = true;
            return .done;
        }
        return dest.push(x);
    }
});

const transformed = z.pipe(.{ z.map(triple), z.filter(even) });
const total = z.pipe(.{ z.fold(0, add), stages.store });

pub fn mapFilter(comptime library: bool, items: []const u32) u64 {
    if (library) {
        return run(z.pipe(.{ transformed, total }), items);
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
        return run(z.pipe(.{ z.map(halfEven), present, total }), items);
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
        const p = z.pipe(.{ z.map(digit), present, stages.take(u32, 3), total });
        return run(p, items);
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
        const p = z.pipe(.{ z.map(checkedHalf), checked, z.map(recover), total });
        return run(p, items);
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
        var result: u64 = 0;
        var live = total.of(u32).init(.{&result}, {});
        _ = live.push(7);
        for (items) |x| _ = live.push(x);
        var i: u32 = 0;
        while (i < end) : (i += 1) _ = live.push(i);
        live.finish();
        return result;
    }
    var sum: u64 = 7;
    for (items) |x| sum = add(sum, x);
    var i: u32 = 0;
    while (i < end) : (i += 1) sum = add(sum, i);
    return sum;
}

// LLVM reduces the range sum to arithmetic, sometimes at a different width.
export fn same_concat_range(ptr: [*]const u32, len: usize, end: u32) u64 {
    return concatenated(with_zrx, ptr[0..len], end);
}

pub fn iterated(comptime library: bool, items: []const u32) u64 {
    const Cursor = struct {
        const Self = @This();
        slice: []const u32,
        pub fn next(self: *Self) ?u32 {
            if (self.slice.len == 0) return null;
            defer self.slice = self.slice[1..];
            return self.slice[0];
        }
    };
    var it = Cursor{ .slice = items };
    if (library) {
        var result: u64 = 0;
        var live = total.of(u32).init(.{&result}, {});
        _ = live.push(7);
        while (it.next()) |x| _ = live.push(x);
        live.finish();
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
        return run(z.pipe(.{ transformed, stages.take(u32, limit), total }), items);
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
        return run(z.pipe(.{ z.filter(even), stages.skip(count), total }), items);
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
        return run(z.pipe(.{ stages.skip(count), whileEven, total }), items);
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

    const p = z.pipe(.{ transformed, stages.take(u32, 3), total });
    var result: u64 = 0;
    var root = p.of(u32).init(.{&result}, {});
    for (items) |item| {
        if (root.push(item) == .done) break;
    }
    root.finish();
    return result;
}

export fn same_manual(ptr: [*]const u32, len: usize) u64 {
    return manual(with_zrx, ptr[0..len]);
}

pub fn flattened(comptime library: bool, rows: anytype) u64 {
    if (library) {
        return run(z.pipe(.{ z.flatten(), total }), rows);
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

pub const Group = stages.Block(4);

pub fn batchItems(comptime library: bool, groups: []const Group) u64 {
    if (library) {
        return run(z.pipe(.{ stages.unpack(4), z.flatten(), total }), groups);
    }
    var sum: u64 = 0;
    // The outer flatten delivers a batch by value. A pointer capture here would
    // borrow the source's storage and skip the copy on the handwritten side.
    for (groups) |group| {
        for (group.slice()) |x| sum = add(sum, x);
    }
    return sum;
}

export fn same_batch_items(ptr: [*]const Group, len: usize) u64 {
    return batchItems(with_zrx, ptr[0..len]);
}

// Stop partway through the second group, including when it arrives on flush.
pub fn batchPrefix(comptime library: bool, items: []const u32) u64 {
    if (library) {
        const p = z.pipe(.{ stages.batch(3), stages.unpack(3), z.flatten(), stages.take(u32, 5), total });
        return run(p, items);
    }
    var sum: u64 = 0;
    var left: usize = 5;
    var group: [3]u32 = undefined;
    var len: usize = 0;
    for (items) |x| {
        group[len] = x;
        len += 1;
        if (len != group.len) continue;
        for (&group) |y| {
            sum = add(sum, y);
            left -= 1;
            if (left == 0) return sum;
        }
        len = 0;
    }
    for (group[0..len]) |y| {
        sum = add(sum, y);
        left -= 1;
        if (left == 0) return sum;
    }
    return sum;
}

// Inlining can change the branch order at a partial final block.
export fn lean_batch_prefix(ptr: [*]const u32, len: usize) u64 {
    return batchPrefix(with_zrx, ptr[0..len]);
}

// A row can stop the stream before, after or partway through delivery.
const Row = []const u32;
const Expand = struct {
    const Self = @This();
    pub const Output = u32;
    pub fn push(_: *Self, row: Row, out: anytype) z.Flow {
        if (row.len == 0) return .more;
        if (row[0] == 0xffff_ffff) return .done;
        if (row[0] == 0xffff_fffe) {
            _ = out.push(row[0]);
            return .done;
        }
        if (row.len == 1) return out.push(row[0]);
        for (row) |x| {
            if (out.push(x) == .done) return .done;
        }
        return .more;
    }
};

pub fn expanded(comptime library: bool, rows: []const Row, comptime limit: ?usize) u64 {
    if (library) {
        const op = z.stream(Expand);
        const p = if (limit) |n| z.pipe(.{ op, stages.take(u32, n), total }) else z.pipe(.{ op, total });
        return run(p, rows);
    }
    var sum: u64 = 0;
    var left: usize = limit orelse 0;
    if (limit == 0) return 0;
    for (rows) |row| {
        if (row.len == 0) continue;
        if (row[0] == 0xffff_ffff) break;
        if (row[0] == 0xffff_fffe) {
            sum +%= row[0];
            break;
        }
        if (row.len == 1) {
            sum +%= row[0];
            if (limit != null) {
                left -= 1;
                if (left == 0) return sum;
            }
        } else {
            for (row) |x| {
                sum +%= x;
                if (limit != null) {
                    left -= 1;
                    if (left == 0) return sum;
                }
            }
        }
    }
    return sum;
}

export fn same_mixed_emit(ptr: [*]const Row, len: usize) u64 {
    return expanded(with_zrx, ptr[0..len], null);
}

// Checking the remaining count at each push can rearrange the exits.
export fn lean_mixed_take(ptr: [*]const Row, len: usize) u64 {
    return expanded(with_zrx, ptr[0..len], 5);
}

fn payload(row: Row) Row {
    return if (row.len == 0) row else row[1..];
}

pub fn payloads(comptime library: bool, rows: []const Row) u64 {
    if (library) {
        return run(z.pipe(.{ z.map(payload), z.flatten(), total }), rows);
    }
    var sum: u64 = 0;
    for (rows) |row| {
        for (payload(row)) |x| sum +%= x;
    }
    return sum;
}

// LLVM may select the offset for an empty row before it enters the loop.
export fn lean_flat_map_slices(ptr: [*]const Row, len: usize) u64 {
    return payloads(with_zrx, ptr[0..len]);
}

fn makeRow(value: u32) [3]u32 {
    return .{ value, value +% 1, triple(value) };
}

pub fn arrays(comptime library: bool, items: []const u32) u64 {
    if (library) {
        return run(z.pipe(.{ z.filter(even), z.map(makeRow), z.flatten(), total }), items);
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
        const p = z.pipe(.{ stages.scan(7), z.fold(0, addWide), stages.store });
        return run(p, items);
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
        const child = z.pipe(.{ z.fold(7, add), stages.take(u64, 1) });
        return run(z.pipe(.{ child, z.fold(10, addWide), stages.store }), items);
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

fn weigh(items: []const u32) u64 {
    const largest = std.mem.max(u32, items);
    return @as(u64, largest) *% items.len;
}

fn weighBatch(group: anytype) u64 {
    return weigh(group.slice());
}

pub fn batched(comptime library: bool, items: []const u32, comptime n: usize) u64 {
    if (library) {
        const p = z.pipe(.{ stages.batch(n), z.map(weighBatch), z.fold(0, addWide), stages.store });
        return run(p, items);
    }
    var sum: u64 = 0;
    var group: [n]u32 = undefined;
    var len: usize = 0;
    for (items) |x| {
        group[len] = x;
        len += 1;
        if (len == group.len) {
            sum +%= weigh(&group);
            len = 0;
        }
    }
    if (len != 0) sum +%= weigh(group[0..len]);
    return sum;
}

// The optimizer can unroll fixed-size blocks differently across capacities.
export fn lean_batch(ptr: [*]const u32, len: usize) u64 {
    return batched(with_zrx, ptr[0..len], 4);
}

export fn lean_batch_eight(ptr: [*]const u32, len: usize) u64 {
    return batched(with_zrx, ptr[0..len], 8);
}

// The callback constructs the row by value. Compare with filling one row
// in place so an additional full-array copy cannot hide in both versions.
fn largeRow(x: u32) [1024]u32 {
    var row: [1024]u32 = undefined;
    for (&row, 0..) |*y, i| y.* = triple(x) +% @as(u32, @intCast(i));
    return row;
}

pub fn largeRows(comptime library: bool, items: []const u32, comptime stop: bool) u64 {
    if (library) {
        const rows = z.pipe(.{ z.map(largeRow), z.flatten() });
        const op = if (stop) z.pipe(.{ rows, stages.take(u32, 5), total }) else z.pipe(.{ rows, total });
        return run(op, items);
    }
    var sum: u64 = 0;
    var left: usize = 5;
    for (items) |x| {
        var row: [1024]u32 = undefined;
        for (&row, 0..) |*y, i| y.* = triple(x) +% @as(u32, @intCast(i));
        for (&row) |y| {
            sum = add(sum, y);
            if (stop) {
                left -= 1;
                if (left == 0) return sum;
            }
        }
    }
    return sum;
}

export fn same_large_rows(ptr: [*]const u32, len: usize) u64 {
    return largeRows(with_zrx, ptr[0..len], false);
}

export fn lean_large_rows_take(ptr: [*]const u32, len: usize) u64 {
    return largeRows(with_zrx, ptr[0..len], true);
}

// A 256-byte intermediate value. Express the lanes explicitly so LLVM
// sees the same vector construction across both map and the direct loop.
fn wideRow(x: u32) [32]u64 {
    const base: @Vector(32, u32) = @splat(triple(x));
    const mask: @Vector(32, u32) = @splat(255);
    return @as(@Vector(32, u64), (base +% std.simd.iota(u32, 32)) & mask);
}

// Keep the scalar version in the behavior suite. Its optimized loop still
// exceeds the lean instruction budget on both baseline targets.
fn scalarRow(x: u32) [32]u64 {
    var row: [32]u64 = undefined;
    for (&row, 0..) |*y, i| y.* = (triple(x) +% @as(u32, @intCast(i))) & 255;
    return row;
}

fn addRow(acc: u64, row: [32]u64) u64 {
    var sum = acc;
    for (row) |x| sum +%= x;
    return sum;
}

pub fn wideRows(comptime library: bool, items: []const u32, comptime vector: bool) u64 {
    const buildRow = if (vector) wideRow else scalarRow;
    if (library) {
        const p = z.pipe(.{ z.map(buildRow), z.fold(0, addRow), stages.store });
        return run(p, items);
    }
    var sum: u64 = 0;
    for (items) |x| sum = addRow(sum, buildRow(x));
    return sum;
}

export fn same_wide_rows(ptr: [*]const u32, len: usize) u64 {
    return wideRows(with_zrx, ptr[0..len], true);
}

// The generator can stop calculating a row as soon as its receiver closes.
pub fn generated(comptime library: bool, items: []const u32) u64 {
    if (library) {
        const generate = z.stream(struct {
            const Self = @This();
            pub const Output = u32;
            pub fn push(_: *Self, x: u32, out: anytype) z.Flow {
                for (0..1024) |i| {
                    const y = triple(x) +% @as(u32, @intCast(i));
                    if (out.push(y) == .done) return .done;
                }
                return .more;
            }
        });
        return run(z.pipe(.{ generate, stages.take(u32, 5), total }), items);
    }
    var left: usize = 5;
    var sum: u64 = 0;
    for (items) |x| {
        for (0..1024) |i| {
            sum = add(sum, triple(x) +% @as(u32, @intCast(i)));
            left -= 1;
            if (left == 0) return sum;
        }
    }
    return sum;
}

export fn same_generated_take(ptr: [*]const u32, len: usize) u64 {
    return generated(with_zrx, ptr[0..len]);
}

// The odd block size can leave a scalar tail.
export fn lean_batch_three(ptr: [*]const u32, len: usize) u64 {
    return batched(with_zrx, ptr[0..len], 3);
}
