const std = @import("std");

pub fn build(b: *std.Build) void {
    const zrx = b.addModule("zrx", .{
        .root_source_file = b.path("src/root.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
    const check = b.addObject(.{ .name = "zrx", .root_module = zrx });
    b.default_step.dependOn(&check.step);
}
