const z = @import("zrx");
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
        p.run(z.fromSlice(items), .{ l, &result, b, s }) catch unreachable;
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

fn adjust(s: Scale, limit: Limit, again: Scale, x: u32) u32 {
    return scale(s, x) +% (limit.value ^ again.factor);
}

pub fn dispatch(comptime library: bool, items: []const u32, k: u32, max: u32) u64 {
    const s = Scale{ .factor = k };
    const l = Limit{ .value = max };
    const b = Bias{ .value = 0 };
    var result: u64 = 0;
    if (library) {
        const r = z.route(.{ z.when(below, z.map(scale)), z.otherwise(z.map(adjust)) });
        const p = z.pipe(.{ r, z.fold(0, sum), z.forEach(store) });
        p.run(z.fromSlice(items), .{ s, &result, b, l }) catch unreachable;
    } else {
        for (items) |x| result +%= if (below(l, x)) scale(s, x) else adjust(s, l, s, x);
    }
    return result;
}

export fn same_di_route(ptr: [*]const u32, len: usize, k: u32, max: u32) u64 {
    return dispatch(with_zrx, ptr[0..len], k, max);
}

const Counter = struct {
    value: u64,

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

fn begin(c: *Counter) Bias {
    return Counter.acquire(c, .{ .factor = 3 });
}

pub fn resources(comptime library: bool, items: []const u32, c: *Counter, k: u32) !void {
    const limit = Limit{ .value = k };
    if (library) {
        const p = z.pipe(.{ z.map(scale), z.fold(7, sum), z.forEach(Counter.record) });
        try p.run(z.fromSlice(items), .{
            z.resource(Counter.open, Counter.close),
            z.resource(begin, Counter.release),
            c,
            limit,
        });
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

    pub fn run(s: Scale, self: *const @This(), out: anytype) !void {
        for (self.items) |x| {
            if (try out.push(scale(s, x)) == .done) break;
        }
    }
};

pub fn produced(comptime library: bool, items: []const u32, k: u32, bias: u64) u64 {
    const s = Scale{ .factor = k };
    const b = Bias{ .value = bias };
    var result: u64 = 0;
    if (library) {
        const p = z.pipe(.{ z.fold(11, sum), z.forEach(store) });
        p.run(Scaled{ .items = items }, .{ s, b, &result }) catch unreachable;
    } else {
        result = 11;
        for (items) |x| result = sum(b, result, scale(s, x));
    }
    return result;
}

export fn same_di_source(ptr: [*]const u32, len: usize, k: u32, bias: u64) u64 {
    return produced(with_zrx, ptr[0..len], k, bias);
}

pub fn branched(comptime library: bool, items: []const u32, k: u32, max: u32, bias: u64) u64 {
    const s = Scale{ .factor = k };
    const l = Limit{ .value = max };
    const b = Bias{ .value = bias };
    var result: u64 = 0;
    if (library) {
        const paths = z.branch(.{ z.map(scale), z.filter(below) });
        const p = z.pipe(.{ paths, z.fold(0, sum), z.forEach(store) });
        p.run(z.fromSlice(items), .{ s, l, b, &result }) catch unreachable;
    } else {
        for (items) |x| {
            result = sum(b, result, scale(s, x));
            if (below(l, x)) result = sum(b, result, x);
        }
    }
    return result;
}

export fn same_di_branch(ptr: [*]const u32, len: usize, k: u32, max: u32, bias: u64) u64 {
    return branched(with_zrx, ptr[0..len], k, max, bias);
}

fn adjusted(b: Bias, x: u32) u64 {
    return b.value +% x;
}

pub fn provided(comptime library: bool, items: []const u32, seed: u64, k: u32) u64 {
    var counter = Counter{ .value = seed };
    const factor = Scale{ .factor = k };
    if (library) {
        const child = z.provide(.{z.resource(Counter.acquire, Counter.release)}, z.map(adjusted));
        z.pipe(.{ child, z.forEach(Counter.record) }).run(z.fromSlice(items), .{ &counter, factor }) catch unreachable;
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
        const child = z.using(.{z.resource(Counter.acquire, Counter.release)}, z.map(adjusted));
        z.pipe(.{ child, z.forEach(Counter.record) }).run(z.fromSlice(items), .{ &counter, factor }) catch unreachable;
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
