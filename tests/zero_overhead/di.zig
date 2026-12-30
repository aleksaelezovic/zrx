//! Runtime dependencies, resource lifetime and borrowing compared with direct calls.
const z = @import("zrx");
const stages = @import("stages.zig");
const with_zrx = @import("variant").with_zrx;

const Scale = struct { factor: u32 };
const Limit = struct { value: u32 };
const Bias = struct { value: u64 };

fn scale(s: Scale, x: anytype) @TypeOf(x) {
    return x *% s.factor;
}

fn below(limit: Limit, x: u32) bool {
    return x < limit.value;
}

fn sum(bias: Bias, acc: u64, x: u32) u64 {
    return acc +% x +% bias.value;
}

fn rows(items: []const u32, _: void) []const u32 {
    return items;
}

const source = z.pipe(.{ z.map(rows), z.flatten() });
const sumPipe = z.pipe(.{ z.fold(0, add), stages.store });
const takeWhile = z.stream(struct {
    const Self = @This();
    pub const Output = u32;
    limit: Limit,
    stopped: bool = false,

    pub fn push(self: *Self, item: u32, dest: anytype) z.Flow {
        if (!below(self.limit, item)) {
            // No unsigned value is below zero. Later pushes stay stopped.
            self.limit.value = 0;
            return .done;
        }
        return dest.push(item);
    }
});
const skipWhile = z.stream(struct {
    const Self = @This();
    pub const Output = u32;
    limit: Limit,
    skipping: bool = true,

    pub fn push(self: *Self, item: u32, dest: anytype) z.Flow {
        if (self.skipping and below(self.limit, item)) return .more;
        self.skipping = false;
        return dest.push(item);
    }
});

pub fn injected(comptime library: bool, items: []const u32, k: u32, max: u32, bias: u64) u64 {
    const s = Scale{ .factor = k };
    const l = Limit{ .value = max };
    const b = Bias{ .value = bias };
    var result: u64 = 0;
    if (library) {
        const p = z.pipe(.{ z.flatten(), z.map(scale), z.filter(below), z.fold(0, sum), stages.store });
        p.once(.{ l, &result, b, s }, items);
    } else {
        for (items) |x| {
            const y = scale(s, x);
            if (below(l, y)) result = sum(b, result, y);
        }
    }
    return result;
}

export fn same_di(ptr: [*]const u32, len: usize, k: u32, max: u32, bias: u64) u64 {
    return injected(with_zrx, ptr[0..len], k, max, bias);
}

pub fn takenWhile(comptime library: bool, items: []const u32, max: u32) u64 {
    const limit = Limit{ .value = max };
    var result: u64 = 0;
    if (library) {
        z.pipe(.{ z.flatten(), takeWhile, sumPipe }).once(.{ limit, &result }, items);
    } else {
        for (items) |x| {
            if (!below(limit, x)) break;
            result +%= x;
        }
    }
    return result;
}

fn add(acc: u64, x: u32) u64 {
    return acc +% x;
}

export fn same_take_while(ptr: [*]const u32, len: usize, max: u32) u64 {
    return takenWhile(with_zrx, ptr[0..len], max);
}

pub fn skippedWhile(comptime library: bool, items: []const u32, max: u32) u64 {
    const limit = Limit{ .value = max };
    var result: u64 = 0;
    if (library) {
        z.pipe(.{ z.flatten(), skipWhile, sumPipe }).once(.{ limit, &result }, items);
    } else {
        var skipping = true;
        for (items) |x| {
            if (skipping and below(limit, x)) continue;
            skipping = false;
            result +%= x;
        }
    }
    return result;
}

export fn same_skip_while(ptr: [*]const u32, len: usize, max: u32) u64 {
    return skippedWhile(with_zrx, ptr[0..len], max);
}

const Counter = struct {
    value: u64,

    fn note(c: *Counter, x: u32) void {
        c.value = c.value *% 31 +% x;
    }

    fn acquire(c: *Counter, s: Scale) Bias {
        c.value +%= 7;
        return .{ .value = c.value +% s.factor };
    }

    fn release(c: *Counter, b: Bias) void {
        c.value +%= b.value;
    }

    fn open(b: Bias, l: Limit) !Scale {
        if (l.value == 0) return error.Closed;
        return .{ .factor = @as(u32, @truncate(b.value)) +% l.value };
    }

    fn close(c: *Counter, s: Scale) void {
        c.value *%= s.factor;
    }

    fn record(c: *Counter, value: u64) void {
        c.value +%= value;
    }
};

const record = z.stream(struct {
    const Self = @This();
    pub const Output = z.End;
    counter: *Counter,
    pub fn push(self: *Self, value: u64, _: void) z.Flow {
        self.counter.record(value);
        return .more;
    }
});

const discard = z.stream(struct {
    const Self = @This();
    pub const Output = z.End;
    pub fn push(_: *Self, _: u32, _: void) z.Flow {
        return .more;
    }
});

// Both callbacks borrow the same counter. Their order affects the answer.
pub fn running(comptime library: bool, items: []const u32, seed: u64) u64 {
    var counter = Counter{ .value = seed };
    if (library) {
        const p = z.pipe(.{ z.flatten(), z.tap(Counter.note), stages.scan(0), record });
        p.once(.{&counter}, items);
    } else {
        var total: u64 = 0;
        for (items) |x| {
            counter.note(x);
            total +%= x;
            counter.record(total);
        }
    }
    return counter.value;
}

export fn same_tap_scan(ptr: [*]const u32, len: usize, seed: u64) u64 {
    return running(with_zrx, ptr[0..len], seed);
}

pub fn drained(comptime library: bool, items: []const u32, seed: u64) u64 {
    var counter = Counter{ .value = seed };
    if (library) {
        z.pipe(.{ z.flatten(), z.tap(Counter.note), discard }).once(.{&counter}, items);
    } else {
        for (items) |x| counter.note(x);
    }
    return counter.value;
}

export fn same_tap_drain(ptr: [*]const u32, len: usize, seed: u64) u64 {
    return drained(with_zrx, ptr[0..len], seed);
}

fn begin(c: *Counter) Bias {
    return Counter.acquire(c, .{ .factor = 3 });
}

pub fn resources(comptime library: bool, items: []const u32, c: *Counter, k: u32) !void {
    const limit = Limit{ .value = k };
    if (library) {
        const p = z.pipe(.{ source, z.map(scale), z.fold(7, sum), record });
        const app = z.app(.{
            z.resource(Counter.open, Counter.close),
            z.resource(begin, Counter.release),
            z.input(*Counter),
            z.input(Limit),
            z.input([]const u32),
            p,
        });
        try app.run(.{ items, limit, c });
    } else {
        const b = begin(c);
        defer c.release(b);
        const s = try Counter.open(b, limit);
        defer c.close(s);
        var result: u64 = 7;
        for (items) |x| result = sum(b, result, scale(s, x));
        c.record(result);
    }
}

pub fn acquired(comptime library: bool, items: []const u32, seed: u64, k: u32) u64 {
    var counter = Counter{ .value = seed };
    resources(library, items, &counter, k) catch return ~counter.value;
    return counter.value;
}

export fn same_di_resources(ptr: [*]const u32, len: usize, seed: u64, k: u32) u64 {
    return acquired(with_zrx, ptr[0..len], seed, k);
}

const scaled = z.stream(struct {
    const Self = @This();
    pub const Output = u32;
    items: []const u32,
    factor: Scale,

    pub fn push(self: *Self, _: void, dest: anytype) z.Flow {
        for (self.items) |x| {
            if (dest.push(scale(self.factor, x)) == .done) return .done;
        }
        return .more;
    }
});

pub fn produced(comptime library: bool, items: []const u32, k: u32, bias: u64) u64 {
    const s = Scale{ .factor = k };
    const b = Bias{ .value = bias };
    var result: u64 = 0;
    if (library) {
        z.pipe(.{ scaled, z.fold(11, sum), stages.store }).run(.{ items, s, b, &result });
    } else {
        result = 11;
        for (items) |x| result = sum(b, result, scale(s, x));
    }
    return result;
}

export fn same_di_source(ptr: [*]const u32, len: usize, k: u32, bias: u64) u64 {
    return produced(with_zrx, ptr[0..len], k, bias);
}

fn adjusted(b: Bias, x: u32) u64 {
    return b.value +% x;
}

pub fn provided(comptime library: bool, items: []const u32, seed: u64, k: u32) u64 {
    var counter = Counter{ .value = seed };
    const factor = Scale{ .factor = k };
    if (library) {
        const p = z.pipe(.{ source, z.map(adjusted), record });
        const child = z.app(.{ z.input(Scale), z.resource(Counter.acquire, Counter.release), p });
        const app = z.app(.{ z.input(*Counter), z.input([]const u32), child });
        app.run(.{ factor, &counter, items }) catch unreachable;
    } else {
        const bias = counter.acquire(factor);
        defer counter.release(bias);
        for (items) |x| counter.record(adjusted(bias, x));
    }
    return counter.value;
}

export fn same_provide(ptr: [*]const u32, len: usize, seed: u64, k: u32) u64 {
    return provided(with_zrx, ptr[0..len], seed, k);
}

pub fn perItem(comptime library: bool, items: []const u32, seed: u64, k: u32) u64 {
    var counter = Counter{ .value = seed };
    const factor = Scale{ .factor = k };
    if (library) {
        const R = z.resources(.{ z.input(*Counter), z.input(Scale), z.resource(Counter.acquire, Counter.release) });
        const p = z.pipe(.{ z.map(adjusted), record });
        for (items) |x| {
            var owner: R = .{};
            const deps = owner.acquire(.{ factor, &counter }) catch unreachable;
            defer owner.release();
            p.once(deps, x);
        }
    } else {
        for (items) |x| {
            const bias = counter.acquire(factor);
            defer counter.release(bias);
            counter.record(adjusted(bias, x));
        }
    }
    return counter.value;
}
export fn same_using(ptr: [*]const u32, len: usize, seed: u64, k: u32) u64 {
    return perItem(with_zrx, ptr[0..len], seed, k);
}

const Total = struct {
    n: u64 = 0,
    fn open() Total {
        return .{};
    }
    fn close(out: *u64, self: *Total) void {
        out.* = self.n;
    }
    fn add(self: *Total, bias: Bias, x: u32) void {
        self.n +%= x +% bias.value;
    }
};

pub fn borrowed(comptime library: bool, items: []const u32) u64 {
    const bias = Bias{ .value = 9 };
    var result: u64 = 0;
    if (library) {
        const terminal = z.stream(struct {
            const Self = @This();
            pub const Output = z.End;
            acc: *Total,
            bias: Bias,
            pub fn push(self: *Self, x: u32, _: void) z.Flow {
                self.acc.add(self.bias, x);
                return .more;
            }
        });
        var owner: z.resources(.{ z.value(bias), z.resource(Total.open, Total.close), z.input(*u64) }) = .{};
        const deps = owner.acquire(.{&result}) catch unreachable;
        defer owner.release();
        var live = terminal.of(u32).init(deps, {});
        for (items) |x| if (live.push(x) == .done) break;
        live.finish();
    } else {
        var total = Total.open();
        defer Total.close(&result, &total);
        for (items) |item| total.add(bias, item);
    }
    return result;
}

export fn same_borrowed(ptr: [*]const u32, len: usize) u64 {
    return borrowed(with_zrx, ptr[0..len]);
}
