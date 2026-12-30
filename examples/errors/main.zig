//! The write result travels through the pipe, including failures.
const std = @import("std");
const zrx = @import("zrx");
const pipe = zrx.pipe;
const flatten = zrx.flatten;
const map = zrx.map;
const tap = zrx.tap;
const terminate = zrx.terminate;

const save = pipe(.{
    flatten(),
    map(write),
    tap(report),
    terminate(),
});

pub fn main() void {
    var buffer: Buffer = .{};
    save.runOne(.{&buffer}, [_]u8{ 10, 20, 30, 40 });
}

const Buffer = struct {
    data: [2]u8 = undefined,
    len: usize = 0,
};
const Status = error{Full}!void;

fn write(buffer: *Buffer, n: u8) Status {
    if (buffer.len == buffer.data.len) return error.Full;
    buffer.data[buffer.len] = n;
    buffer.len += 1;
}

fn report(buffer: *const Buffer, result: Status) void {
    result catch |err| std.debug.print("saved: {d}, stopped: {s}\n", .{ buffer.len, @errorName(err) });
}
