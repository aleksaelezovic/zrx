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
    z.run(z.fromSlice(ptr[0..len]), z.pipe(.{ first, z.fold(0, add), z.forEach(store) }));
    return result;
}
