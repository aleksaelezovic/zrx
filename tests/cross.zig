//! Compile a complete pipe for targets without an operating system.
const z = @import("zrx");

fn run(comptime app: z.Operator, items: []const u32) void {
    var stream: app.Stream(u32) = .empty;
    var recv = stream.init() catch unreachable;
    defer recv.deinit();
    for (items) |x| if (recv.push(x) == .done) break;
}

fn add(sum: u64, value: u32) u64 {
    return sum +% value;
}

fn even(value: u32) bool {
    return value % 2 == 0;
}

var result: u64 = 0;
fn store(value: u64) void {
    result = value;
}

export fn total(ptr: [*]const u32, len: usize) u64 {
    const first = z.pipe(.{ z.filter(even), z.take(2) });
    run(z.pipe(.{ first, z.fold(0, add), z.forEach(store) }), ptr[0..len]);
    return result;
}

var observed: u64 = 0;

fn note(x: u32) void {
    observed +%= x;
}

export fn runningTotal(ptr: [*]const u32, len: usize) u64 {
    observed = 0;
    result = 0;
    const p = z.pipe(.{ z.skip(1), z.tap(note), z.takeWhile(even), z.scan(0, add), z.forEach(store) });
    run(p, ptr[0..len]);
    return observed ^ result;
}

fn halfEven(x: u32) ?u32 {
    return if (even(x)) x / 2 else null;
}

export fn selectedTotal(ptr: [*]const u32, len: usize) u64 {
    observed = 0;
    const p = z.pipe(.{ z.skipWhile(even), z.filterMap(halfEven), z.tap(note), z.drain() });
    run(p, ptr[0..len]);
    return observed;
}

export fn joinedTotal(ptr: [*]const u32, len: usize, end: u32) u64 {
    const input_items = z.concat(.{ z.fromSlice(ptr[0..len]), z.range(u32, 0, end) });
    z.run(z.pipe(.{ z.take(3), z.fold(0, add), z.forEach(store) }), input_items) catch unreachable;
    return result;
}

const Factor = struct { value: u32 };

fn scale(factor: Factor, value: u32) u32 {
    return factor.value *% value;
}

var input: Factor = undefined;
fn read() Factor {
    return input;
}
fn close(_: Factor) void {}

export fn scaledTotal(ptr: [*]const u32, len: usize, k: u32) u64 {
    const p = z.pipe(.{ z.map(scale), z.fold(0, add), z.forEach(store) });
    input = .{ .value = k };
    run(z.provide(p, .{z.resource(read, close)}), ptr[0..len]);
    return result;
}

export fn scopedTotal(ptr: [*]const u32, len: usize) u64 {
    const p = z.provide(.{
        z.using(.{}, z.map(scale)), z.fold(0, add), z.forEach(store),
    }, .{z.value(Factor{ .value = 3 })});
    run(p, ptr[0..len]);
    return result;
}
