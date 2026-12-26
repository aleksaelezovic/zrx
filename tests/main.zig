//! Exercise automatic and manual installation with a real process context.
const std = @import("std");
const z = @import("zrx");

const Source = struct {
    pub const Item = u8;

    pub fn run(io: std.Io, _: @This(), recv: anytype) void {
        _ = std.Io.Clock.awake.now(io);
        _ = recv.push(42);
    }
};

var sum: u32 = 0;

fn save(allocator: std.mem.Allocator, item: u8) void {
    const copy = allocator.create(u8) catch @panic("allocation failed");
    defer allocator.destroy(copy);
    copy.* = item;
    sum += copy.*;
}

const app = z.provide(z.forEach(save), .{ z.process.io, z.process.allocator, z.process.init });
const automatic = z.main(app, Source{});

pub fn main(context: std.process.Init) !void {
    try automatic(context);
    var stream: app.Stream(u8) = .empty;
    try std.testing.expectError(error.MissingProcessInit, stream.init());

    z.process.install(context);
    defer z.process.uninstall();
    var input = try stream.init();
    defer input.deinit();
    _ = input.push(1);
    try std.testing.expectEqual(43, sum);
}
