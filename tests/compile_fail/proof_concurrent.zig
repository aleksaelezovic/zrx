const z = @import("zrx");
const p = z.ext.proof;

const std = @import("std");
fn fail(_: anyerror) void {}

test {
    z.program(z.fromValue(@as(u8, 12)), .{ z.concurrent(2, .{p.assert(z.ge(10))}), z.drain() }).run(.{ std.testing.io, z.rescue(fail) });
}
