const std = @import("std");
const z = @import("zrx");
const Log = struct {};

fn save(_: u8) void {}
test {
    const reader = z.reader(z.File(Log), 16);
    const app = z.provide(.{
        z.value(std.testing.io), z.stdin(Log), reader, reader,
    }, z.forEach(save));
    try z.run(app, z.fromSlice("x"));
}
