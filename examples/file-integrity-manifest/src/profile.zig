//! With no arguments inspect the program without touching the filesystem.
//! With OUTPUT FILE... run the manifest and report the same stages.
const std = @import("std");
const app = @import("app");
const zrx = @import("zrx");
const perf = zrx.ext.perf;
const process = zrx.ext.process;
const program = zrx.program;
const fromSlice = zrx.fromSlice;
const fileWriter = zrx.ext.fs.fileWriter;
const stderr = process.stderr;
const rescue = zrx.rescue;
const fatal = process.fail(.{ .status = app.status.failed, .prefix = "fatal" });

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 2) return error.ExpectedOutputAndFiles;
    const measure = args.len > 2;
    const paths = if (measure) args[2..] else args[0..0];
    var exit: process.Exit = .{};
    const work = program(fromSlice(paths), app.manifest);
    const deps = .{
        init.io,
        &exit,
        rescue(fatal).provide(.{stderr(process.Stderr, 256)}),
        fileWriter(app.Manifest, if (measure) args[1] else "", 8192, .{ .mode = .publish }),
    };
    var buffer: [8192]u8 = undefined;
    var out = std.Io.File.stdout().writer(init.io, &buffer);
    if (measure) {
        var report: perf.Report(@TypeOf(work)) = .{};
        perf.measured(work).run(deps ++ .{&report});
        try report.write(&out.interface, if (exit.code == app.status.failed) .failed else .succeeded);
    } else {
        try perf.layout(work, @TypeOf(deps)).write(&out.interface);
    }
    try out.interface.flush();
    return exit.code;
}
