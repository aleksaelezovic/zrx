const std = @import("std");
const builtin = @import("builtin");
const compile_fail = @import("tests/compile_fail.zig");

comptime {
    const required = std.mem.trim(u8, @embedFile(".zigversion"), " \t\r\n");
    if (!std.mem.eql(u8, builtin.zig_version_string, required))
        @compileError("zrx requires exactly Zig " ++ required ++ " (see .zigversion)");
}

/// Behavior suites also exercise manual execution through the test-only module.
const suites = .{ "pipes", "operators", "di", "scopes", "sources" };

/// Targets whose optimized code the zero-overhead check compares. Fixed, so
/// the result does not depend on the machine running the build.
const code_targets = .{ "aarch64-linux", "x86_64-linux" };

/// Targets without an operating system that an inline pipe must compile for.
const freestanding_targets = .{ "wasm32-freestanding", "thumb-freestanding-eabi" };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const zrx = b.addModule("zrx", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize });

    const testing = b.createModule(.{ .root_source_file = b.path("src/testing.zig"), .target = target, .optimize = optimize });

    const test_step = b.step("test", "Run every check that does not need another target's toolchain");
    const unit = b.step("unit", "Run the behavior suites");
    const contracts = b.step("contracts", "Check that misuse fails to compile with the intended message");
    const zero_overhead = b.step("zero-overhead", "Compare the optimized code of pipes with hand-written loops");
    const fmt = b.step("fmt", "Check formatting");
    const cross = b.step("cross", "Compile an inline pipe for targets without an operating system");
    const check = b.step("check", "fmt, test and cross");
    test_step.dependOn(unit);
    test_step.dependOn(contracts);
    test_step.dependOn(zero_overhead);
    check.dependOn(fmt);
    check.dependOn(test_step);
    check.dependOn(cross);
    b.default_step.dependOn(test_step);

    inline for (suites) |name| {
        const suite = b.addTest(.{ .name = name, .root_module = b.createModule(.{
            .root_source_file = b.path("tests/" ++ name ++ ".zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zrx_test", .module = testing }},
        }) });
        const run = b.addRunArtifact(suite);
        unit.dependOn(&run.step);
        b.step("test-" ++ name, "Run the " ++ name ++ " suite").dependOn(&run.step);
    }

    const entry = b.addExecutable(.{ .name = "test-main", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zrx", .module = zrx }},
    }) });
    const run_entry = b.addRunArtifact(entry);
    run_entry.addFileArg(b.addWriteFiles().add("lines.txt", "abc\nabcd"));
    run_entry.setStdIn(.{ .bytes = "first\nsecond\nthird\n" });
    unit.dependOn(&run_entry.step);

    inline for (compile_fail.cases) |case| {
        const invalid = b.addTest(.{ .name = case[0], .root_module = b.createModule(.{
            .root_source_file = b.path("tests/compile_fail/" ++ case[0] ++ ".zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zrx", .module = zrx },
                .{ .name = "zrx_test", .module = testing },
            },
        }) });
        invalid.expect_errors = .{ .contains = case[1] };
        contracts.dependOn(&invalid.step);
    }

    const same_code = b.addExecutable(.{ .name = "same_code", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/same_code.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    }) });
    // The comparison itself is code that can be wrong: it has tests of its own.
    const same_code_tests = b.addTest(.{ .name = "same_code", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/same_code.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    }) });
    zero_overhead.dependOn(&b.addRunArtifact(same_code_tests).step);
    inline for (code_targets) |triple| {
        const resolved = b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = triple, .cpu_features = "baseline" }) catch unreachable);
        const compare = b.addRunArtifact(same_code);
        compare.setName("same code on " ++ triple);
        inline for (.{ true, false }) |with_zrx| {
            // Strip debug metadata only for the IR comparison, keeping the
            // behavioral fixture consistent with its importing test module.
            const cases = casesModule(b, resolved, .ReleaseFast, with_zrx);
            cases.strip = true;
            const object = b.addObject(.{
                .name = "cases-" ++ triple ++ (if (with_zrx) "-zrx" else "-hand"),
                .root_module = cases,
                .use_llvm = true,
            });
            compare.addFileArg(object.getEmittedLlvmIr());
        }
        zero_overhead.dependOn(&compare.step);
    }
    const behavior = b.addTest(.{ .name = "zero-overhead-behavior", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/zero_overhead/behavior.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "cases", .module = casesModule(b, target, optimize, true) }},
    }) });
    zero_overhead.dependOn(&b.addRunArtifact(behavior).step);

    inline for (freestanding_targets) |triple| {
        const resolved = b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = triple }) catch unreachable);
        const object = b.addObject(.{ .name = "cross-" ++ triple, .root_module = b.createModule(.{
            .root_source_file = b.path("tests/cross.zig"),
            .target = resolved,
            .optimize = .ReleaseFast,
            .imports = &.{.{ .name = "zrx", .module = b.createModule(.{
                .root_source_file = b.path("src/root.zig"),
                .target = resolved,
                .optimize = .ReleaseFast,
            }) }},
        }) });
        _ = object.getEmittedBin();
        cross.dependOn(&object.step);
    }

    fmt.dependOn(&b.addFmt(.{ .paths = &.{
        b.path("build.zig"), b.path("build.zig.zon"), b.path("src"),
        b.path("tests"),     b.path("tools"),
    }, .check = true }).step);
}

fn casesModule(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    with_zrx: bool,
) *std.Build.Module {
    const variant = b.addOptions();
    variant.addOption(bool, "with_zrx", with_zrx);
    return b.createModule(.{
        .root_source_file = b.path("tests/zero_overhead/cases.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zrx_test", .module = b.createModule(.{
                .root_source_file = b.path("src/testing.zig"),
                .target = target,
                .optimize = optimize,
            }) },
            .{ .name = "variant", .module = variant.createModule() },
        },
    });
}
