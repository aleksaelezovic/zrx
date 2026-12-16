const std = @import("std");
const builtin = @import("builtin");

comptime {
    const required = std.mem.trim(u8, @embedFile(".zigversion"), " \t\r\n");
    if (!std.mem.eql(u8, builtin.zig_version_string, required))
        @compileError("file-integrity-manifest requires exactly Zig " ++ required);
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const zrx = b.dependency("zrx", .{ .target = target, .optimize = optimize }).module("zrx");
    // One module: the program, its pipe and `main`.
    const app = b.addModule("app", .{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zrx", .module = zrx }},
    });
    const exe = b.addExecutable(.{ .name = "file-integrity-manifest", .root_module = app });
    b.installArtifact(exe);

    const limits = b.addOptions();
    limits.addOption(usize, "max_workers", b.option(usize, "max-workers", "Maximum benchmark worker count") orelse 8);
    limits.addOption(?usize, "queue_bytes", b.option(usize, "queue-bytes", "Budget for output queue slots"));
    limits.addOption(?u64, "target", b.option(u64, "target-files-per-s", "Minimum median files per second"));
    limits.addOption(?u64, "p95", b.option(u64, "max-p95-ns", "Maximum p95 whole run time"));
    const bench = tool(b, app, zrx, "bench", "Benchmark and verify ordinary manifest variants on FILE...");
    bench.root_module.addOptions("limits", limits);
    const profile = tool(b, app, zrx, "profile", "Print layout or count flows for OUTPUT FILE...");

    const integration_module = b.createModule(.{
        .root_source_file = b.path("tests/integration.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "app", .module = app },
            .{ .name = "zrx", .module = zrx },
        },
    });
    const options = b.addOptions();
    options.addOptionPath("executable", exe.getEmittedBin());
    options.addOptionPath("bench", bench.getEmittedBin());
    options.addOptionPath("profile", profile.getEmittedBin());
    integration_module.addOptions("options", options);
    const integration = b.addTest(.{ .root_module = integration_module });

    const tests = b.step("test", "Run the pipe with injected output, and the executable");
    tests.dependOn(&b.addRunArtifact(integration).step);
    const analysis = b.addTest(.{ .root_module = bench.root_module });
    tests.dependOn(&b.addRunArtifact(analysis).step);
    const check = b.step("check", "Check formatting and run every test");
    check.dependOn(tests);
    check.dependOn(&exe.step);
    check.dependOn(&b.addFmt(.{
        .paths = &.{ b.path("build.zig"), b.path("build.zig.zon"), b.path("src"), b.path("tests") },
        .check = true,
    }).step);
}

fn tool(b: *std.Build, app: *std.Build.Module, zrx: *std.Build.Module, comptime name: []const u8, help: []const u8) *std.Build.Step.Compile {
    const exe = b.addExecutable(.{ .name = name, .root_module = b.createModule(.{
        .root_source_file = b.path("src/" ++ name ++ ".zig"),
        .target = app.resolved_target,
        .optimize = app.optimize,
        .imports = &.{ .{ .name = "app", .module = app }, .{ .name = "zrx", .module = zrx } },
    }) });
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    run.has_side_effects = true;
    b.step(name, help).dependOn(&run.step);
    return exe;
}
