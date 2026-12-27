const internal = @import("zrx_test");
const z = internal.zrx;
const with_zrx = @import("variant").with_zrx;

// Model an application that acquires external values from its environment.
// Only these benchmark fixtures use the slots, overwritten before every run.
fn Input(T: type) type {
    return struct {
        var data: T = undefined;
        fn read() T {
            return data;
        }
        fn close(_: T) void {
            if (@typeInfo(T) == .pointer) data = undefined;
        }
        const binding = z.resource(read, close);
    };
}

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

fn store(out: *u64, value: u64) void {
    out.* = value;
}

pub fn injected(comptime library: bool, items: []const u32, k: u32, max: u32, bias: u64) u64 {
    const s = Scale{ .factor = k };
    const l = Limit{ .value = max };
    const b = Bias{ .value = bias };
    var result: u64 = 0;
    if (library) {
        const p = z.pipe(.{ z.map(scale), z.filter(below), z.fold(0, sum), z.forEach(store) });
        Input(Limit).data = l;
        Input(*u64).data = &result;
        Input(Bias).data = b;
        Input(Scale).data = s;
        const app = z.provide(p, .{ Input(Limit).binding, Input(*u64).binding, Input(Bias).binding, Input(Scale).binding });
        internal.run(app, z.fromSlice(items)) catch unreachable;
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
        Input(Limit).data = limit;
        Input(*u64).data = &result;
        const p = z.provide(.{ z.takeWhile(below), z.fold(0, add), z.forEach(store) }, .{
            Input(Limit).binding, Input(*u64).binding,
        });
        z.run(p, z.fromSlice(items)) catch unreachable;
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
        Input(Limit).data = limit;
        Input(*u64).data = &result;
        const p = z.provide(.{ z.skipWhile(below), z.fold(0, add), z.forEach(store) }, .{
            Input(Limit).binding, Input(*u64).binding,
        });
        z.run(p, z.fromSlice(items)) catch unreachable;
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

// Both callbacks borrow the same counter. Their order affects the answer.
pub fn running(comptime library: bool, items: []const u32, seed: u64) u64 {
    var counter = Counter{ .value = seed };
    if (library) {
        Input(*Counter).data = &counter;
        const p = z.provide(.{
            z.tap(Counter.note), z.scan(0, add), z.forEach(Counter.record),
        }, .{Input(*Counter).binding});
        z.run(p, z.fromSlice(items)) catch unreachable;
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
        Input(*Counter).data = &counter;
        const p = z.provide(.{ z.tap(Counter.note), z.drain() }, .{Input(*Counter).binding});
        z.run(p, z.fromSlice(items)) catch unreachable;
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
        const p = z.pipe(.{ z.map(scale), z.fold(7, sum), z.forEach(Counter.record) });
        Input(*Counter).data = c;
        Input(Limit).data = limit;
        const app = z.provide(p, .{
            z.resource(Counter.open, Counter.close),
            z.resource(begin, Counter.release),
            Input(*Counter).binding,
            Input(Limit).binding,
        });
        try internal.run(app, z.fromSlice(items));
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

const Scaled = struct {
    pub const Item = u32;
    items: []const u32,

    pub fn run(self: *const @This(), ctx: anytype) void {
        const s = ctx.get(Scale);
        for (self.items) |x| {
            if (ctx.push(scale(s, x)) == .done) break;
        }
    }
};

pub fn produced(comptime library: bool, items: []const u32, k: u32, bias: u64) u64 {
    const s = Scale{ .factor = k };
    const b = Bias{ .value = bias };
    var result: u64 = 0;
    if (library) {
        const p = z.pipe(.{ z.fold(11, sum), z.forEach(store) });
        Input(Scale).data = s;
        Input(Bias).data = b;
        Input(*u64).data = &result;
        const app = z.provide(p, .{ Input(Scale).binding, Input(Bias).binding, Input(*u64).binding });
        internal.run(app, Scaled{ .items = items }) catch unreachable;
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
        Input(Scale).data = factor;
        Input(*Counter).data = &counter;
        const child = z.provide(z.map(adjusted), .{ Input(Scale).binding, z.resource(Counter.acquire, Counter.release) });
        const app = z.provide(.{ child, z.forEach(Counter.record) }, .{Input(*Counter).binding});
        internal.run(app, z.fromSlice(items)) catch unreachable;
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
        Input(Scale).data = factor;
        Input(*Counter).data = &counter;
        const child = z.using(.{ Input(Scale).binding, z.resource(Counter.acquire, Counter.release) }, z.map(adjusted));
        const app = z.provide(.{ child, z.forEach(Counter.record) }, .{Input(*Counter).binding});
        internal.run(app, z.fromSlice(items)) catch unreachable;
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
        Input(*u64).data = &result;
        const app = z.provide(z.forEach(Total.add), .{ z.value(bias), z.resource(Total.open, Total.close), Input(*u64).binding });
        var stream: app.Stream(u32) = .empty;
        var input = stream.init() catch unreachable;
        defer input.deinit();
        for (items) |item| if (input.push(item) == .done) break;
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
