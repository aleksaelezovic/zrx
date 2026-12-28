const std = @import("std");
const z = @import("zrx");
const Log = struct {};

fn save(_: u8) void {}
test {
    const app = z.provide(.{
        z.value(std.testing.io),   z.stdin(Log),
        z.reader(z.File(Log), 16), .{.{z.reader(z.File(Log), 32)}},
    }, z.forEach(save));
    try z.run(app, z.fromSlice("x"));
}
