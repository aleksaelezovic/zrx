const std = @import("std");
const z = @import("zrx");
const Log = struct {};

fn ignore(_: anytype) void {}
test {
    const app = z.provide(z.forEach(ignore), .{
        z.value(std.testing.io), z.stdin(Log), z.reader(z.File(Log), 8),
    });
    try z.run(app, z.lines(z.Reader(Log), 8));
}
