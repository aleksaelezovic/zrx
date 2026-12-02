const std = @import("std");
const zrx = @import("zrx");
const app = @import("main.zig").app;

pub fn main(init: std.process.Init) !void {
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    const graph = zrx.inspect(app);
    try zrx.ext.graphviz.write(graph, &stdout.interface);
    try stdout.interface.flush();
}
