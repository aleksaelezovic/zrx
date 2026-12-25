//! Compile a complete pipe for targets without an operating system.
const z = @import("zrx");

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
    z.pipe(.{ first, z.fold(0, add), z.forEach(store) }).run(z.fromSlice(ptr[0..len]), .{}) catch unreachable;
    return result;
}

export fn routedTotal(ptr: [*]const u32, len: usize) u64 {
    const r = z.route(.{ z.when(even, z.take(1)), z.otherwise(z.take(2)) });
    const paths = z.branch(.{ r, z.take(3) });
    z.pipe(.{ paths, z.fold(0, add), z.forEach(store) }).run(z.fromSlice(ptr[0..len]), .{}) catch unreachable;
    return result;
}

const Factor = struct { value: u32 };

fn scale(factor: Factor, value: u32) u32 {
    return factor.value *% value;
}

export fn scaledTotal(ptr: [*]const u32, len: usize, k: u32) u64 {
    const p = z.pipe(.{ z.map(scale), z.fold(0, add), z.forEach(store) });
    p.run(z.fromSlice(ptr[0..len]), .{Factor{ .value = k }}) catch unreachable;
    return result;
}

export fn scopedTotal(ptr: [*]const u32, len: usize) u64 {
    const p = z.provide(.{Factor{ .value = 3 }}, .{
        z.using(.{}, z.map(scale)), z.fold(0, add), z.forEach(store),
    });
    p.run(z.fromSlice(ptr[0..len]), .{}) catch unreachable;
    return result;
}
