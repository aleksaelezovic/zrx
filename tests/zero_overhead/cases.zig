//! The build compares exported functions with their handwritten equivalents.
//! The behavior tests also call both implementations on the same inputs.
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

var result: u64 = 0;
fn store(x: u64) void {
    result = x;
}

const transformed = z.pipe(.{ z.map(triple), z.filter(even) });
const total = z.pipe(.{ z.fold(0, add), z.forEach(store) });

pub fn mapFilter(comptime library: bool, items: []const u32) u64 {
    if (library) {
        z.pipe(.{ transformed, total }).run(z.fromSlice(items), .{}) catch unreachable;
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

pub fn first(comptime library: bool, items: []const u32, comptime limit: usize) u64 {
    if (library) {
        z.pipe(.{ transformed, z.take(limit), total }).run(z.fromSlice(items), .{}) catch unreachable;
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

pub fn manual(comptime library: bool, items: []const u32) u64 {
    if (!library) return first(false, items, 3);

    const p = z.pipe(.{ transformed, z.take(3), total });
    var root = p.asRoot(u32, &z.empty_di);
    for (items) |item| {
        if (root.push(item) == .done) break;
    }
    root.close();
    return result;
}

export fn same_manual(ptr: [*]const u32, len: usize) u64 {
    return manual(with_zrx, ptr[0..len]);
}

pub fn flattened(comptime library: bool, rows: anytype) u64 {
    if (library) {
        z.pipe(.{ z.flatten(), total }).run(z.fromSlice(rows), .{}) catch unreachable;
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
        z.pipe(.{ z.filter(even), z.map(makeRow), z.flatten(), total }).run(z.fromSlice(items), .{}) catch unreachable;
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

// The first fold's flush closes take. The second fold still has to flush.
pub fn flushed(comptime library: bool, items: []const u32) u64 {
    if (library) {
        const child = z.pipe(.{ z.fold(7, add), z.take(1) });
        z.pipe(.{ child, z.fold(10, addWide), z.forEach(store) }).run(z.fromSlice(items), .{}) catch unreachable;
        return result;
    }
    var sum: u64 = 7;
    for (items) |value| sum = add(sum, value);
    return sum +% 10;
}

export fn same_flush(ptr: [*]const u32, len: usize) u64 {
    return flushed(with_zrx, ptr[0..len]);
}

var other: u64 = 0;
fn storeOther(x: u64) void {
    other = x;
}

pub fn branched(comptime library: bool, items: []const u32) u64 {
    if (library) {
        const p = z.branch(.{ total, .{ z.filter(even), z.fold(7, add), z.forEach(storeOther) } });
        p.run(z.fromSlice(items), .{}) catch unreachable;
        return result +% other;
    }
    var all: u64 = 0;
    var selected: u64 = 7;
    for (items) |x| {
        all +%= x;
        if (even(x)) selected +%= x;
    }
    return all +% selected;
}

export fn same_branch(ptr: [*]const u32, len: usize) u64 {
    return branched(with_zrx, ptr[0..len]);
}

pub fn joined(comptime library: bool, items: []const u32) u64 {
    if (library) {
        const b = z.branch(.{ z.map(triple), z.filter(even) });
        z.pipe(.{ b, total }).run(z.fromSlice(items), .{}) catch unreachable;
        return result;
    }
    var sum: u64 = 0;
    for (items) |x| {
        sum +%= triple(x);
        if (even(x)) sum +%= x;
    }
    return sum;
}

export fn same_joined(ptr: [*]const u32, len: usize) u64 {
    return joined(with_zrx, ptr[0..len]);
}

fn tally(n: u32, _: u32) u32 {
    return n +% 1;
}
fn combine(a: u64, stat: anytype) u64 {
    return switch (stat) {
        .sum => |x| a +% x,
        .count => |x| a *% 3 +% x,
    };
}

pub fn tagged(comptime library: bool, items: []const u32) u64 {
    if (library) {
        const b = z.branch(.{
            .sum = z.fold(0, add),
            .count = z.fold(0, tally),
        });
        z.pipe(.{ b, z.fold(0, combine), z.forEach(store) }).run(z.fromSlice(items), .{}) catch unreachable;
        return result;
    }
    var sum: u64 = 0;
    var count: u32 = 0;
    for (items) |x| {
        sum +%= x;
        count +%= 1;
    }
    return sum *% 3 +% count;
}

export fn same_tagged(ptr: [*]const u32, len: usize) u64 {
    return tagged(with_zrx, ptr[0..len]);
}

fn increment(x: u32) u32 {
    return x +% 1;
}

pub fn routed(comptime library: bool, items: []const u32) u64 {
    if (library) {
        const r = z.route(.{ z.when(even, .{z.map(triple)}), z.otherwise(z.map(increment)) });
        z.pipe(.{ r, total }).run(z.fromSlice(items), .{}) catch unreachable;
        return result;
    }
    var sum: u64 = 0;
    for (items) |x| sum +%= if (even(x)) triple(x) else increment(x);
    return sum;
}

export fn same_route(ptr: [*]const u32, len: usize) u64 {
    return routed(with_zrx, ptr[0..len]);
}

fn divisibleByThree(x: u32) bool {
    return x % 3 == 0;
}

fn square(x: u32) u32 {
    return x *% x;
}

pub fn threeWay(comptime library: bool, items: []const u32, by: u32) u64 {
    const Factor = struct {
        by: u32,

        fn multiply(self: @This(), x: u32) u32 {
            return x *% self.by;
        }
    };
    const factor = Factor{ .by = by };
    if (library) {
        const r = z.route(.{
            z.when(even, z.map(Factor.multiply)),
            z.when(divisibleByThree, z.map(square)),
            z.otherwise(z.map(increment)),
        });
        z.pipe(.{ r, total }).run(z.fromSlice(items), .{factor}) catch unreachable;
        return result;
    }
    var sum: u64 = 0;
    for (items) |x| {
        const y = if (even(x)) factor.multiply(x) else if (divisibleByThree(x)) square(x) else increment(x);
        sum +%= y;
    }
    return sum;
}

export fn same_three_way(ptr: [*]const u32, len: usize, by: u32) u64 {
    return threeWay(with_zrx, ptr[0..len], by);
}

pub fn routedFolds(comptime library: bool, items: []const u32) u64 {
    if (library) {
        const r = z.route(.{ z.when(even, z.fold(7, add)), z.otherwise(z.fold(11, add)) });
        z.pipe(.{ r, z.fold(0, addWide), z.forEach(store) }).run(z.fromSlice(items), .{}) catch unreachable;
        return result;
    }
    var a: u64 = 7;
    var b: u64 = 11;
    for (items) |x| {
        if (even(x)) a +%= x else b +%= x;
    }
    return a +% b;
}

export fn same_route_folds(ptr: [*]const u32, len: usize) u64 {
    return routedFolds(with_zrx, ptr[0..len]);
}

pub const di = @import("di.zig");

comptime {
    _ = di;
}

const Checksum = struct {
    value: u64 = 0,

    pub fn push(self: *@This(), x: u32) z.Flow {
        self.value ^= x;
        return .more;
    }
};

pub fn receiver(comptime library: bool, items: []const u32) u64 {
    if (!library) {
        var hash: u64 = 0;
        for (items) |x| {
            const n = triple(x);
            if (even(n)) hash ^= n;
        }
        return hash;
    }

    var out: Checksum = .{};
    var root = transformed.asRootWithReceiver(u32, &z.empty_di, &out);
    for (items) |item| {
        if (root.push(item) == .done) break;
    }
    root.close();
    return out.value;
}

export fn same_receiver(ptr: [*]const u32, len: usize) u64 {
    return receiver(with_zrx, ptr[0..len]);
}

pub fn receiverRoute(comptime library: bool, items: []const u32) u64 {
    if (!library) {
        var hash: u64 = 0;
        for (items) |x| hash ^= if (even(x)) triple(x) else increment(x);
        return hash;
    }

    var out: Checksum = .{};
    const paths = z.route(.{ z.when(even, z.map(triple)), z.otherwise(z.map(increment)) });
    var root = paths.asRootWithReceiver(u32, &z.empty_di, &out);
    for (items) |item| {
        if (root.push(item) == .done) break;
    }
    root.close();
    return out.value;
}

export fn same_receiver_route(ptr: [*]const u32, len: usize) u64 {
    return receiverRoute(with_zrx, ptr[0..len]);
}

const FirstTwo = struct {
    value: u64 = 0,
    count: u32 = 0,

    pub fn push(self: *@This(), x: u32) z.Flow {
        self.value +%= x;
        self.count += 1;
        return if (self.count == 2) .done else .more;
    }
};

pub fn receiverLimit(comptime library: bool, items: []const u32) u64 {
    if (!library) {
        var sum: u64 = 0;
        var count: u32 = 0;
        for (items) |x| {
            const n = triple(x);
            if (!even(n)) continue;
            sum +%= n;
            count += 1;
            if (count == 2) break;
        }
        return sum;
    }

    var out: FirstTwo = .{};
    var root = transformed.asRootWithReceiver(u32, &z.empty_di, &out);
    for (items) |item| {
        if (root.push(item) == .done) break;
    }
    root.close();
    return out.value;
}

export fn same_receiver_limit(ptr: [*]const u32, len: usize) u64 {
    return receiverLimit(with_zrx, ptr[0..len]);
}
