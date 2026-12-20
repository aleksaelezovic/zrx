//! Compiled for targets without an operating system: a pipe that starts no
//! task needs no `std.Io`.
const z = @import("zrx");

fn add(sum: u64, value: u32) u64 {
    return sum +% value;
}
fn even(value: u32) bool {
    return value % 2 == 0;
}
const Result = struct { out: *u64 };
fn store(result: Result, value: u64) void {
    result.out.* = value;
}

export fn total(ptr: [*]const u32, len: usize, out: *u64) void {
    const p = z.pipe(.{
        z.branch(.{
            z.filter(even),
            z.take(2),
        }),
        z.fold(@as(u64, 0), add),
        z.forEach(store),
    });
    p.run(z.fromSlice(ptr[0..len]), .{Result{ .out = out }}) catch |err| switch (err) {};
}
