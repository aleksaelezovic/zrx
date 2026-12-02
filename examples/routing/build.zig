const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dependency = b.dependency("zrx", .{ .target = target, .optimize = optimize });
    const inspect = b.addExecutable(.{ .name = "inspect-routing", .root_module = b.createModule(.{
        .root_source_file = b.path("inspect.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zrx", .module = dependency.module("zrx") }},
    }) });
    b.default_step.dependOn(&b.addRunArtifact(inspect).step);
    const check = b.addRunArtifact(inspect);
    check.expectStdOutMatch("kind == .refund");
    check.expectStdOutMatch("-cents");
    check.expectStdOutMatch("<B>rejoin</B>");
    check.expectStdOutMatch("<B>fold</B><BR/>sum");
    b.step("test", "Render the app's program through the package API").dependOn(&check.step);
}
