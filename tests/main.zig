//! Exercise automatic and manual installation with a real process context.
//! The build supplies a runtime file path and three lines on stdin.
const std = @import("std");
const z = @import("zrx");

const Source = struct {
    pub const Item = u8;

    pub fn run(_: @This(), ctx: anytype) void {
        const io = ctx.get(std.Io);
        _ = std.Io.Clock.awake.now(io);
        _ = ctx.push(42);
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

const Log = struct {};
const Second = struct {};
const Input = z.Reader(Log);
const ReadError = error{ ReadFailed, StreamTooLong };
const process = .{ z.process.init, z.process.io };
const file_lines = [_][]const u8{ "abc", "abcd" };
var file_count: usize = 0;
var view_error: ?ReadError = null;

fn path(ctx: std.process.Init) ![]const u8 {
    const args = try ctx.minimal.args.toSlice(ctx.arena.allocator());
    if (args.len != 2) return error.ExpectedFilePath;
    return args[1];
}

fn checkLine(expected: []const u8, actual: []const u8) void {
    std.testing.expectEqualStrings(expected, actual) catch @panic("unexpected line");
}

fn checkFile(other: z.Reader(Second), item: ReadError!z.Line(4)) void {
    const line = item catch @panic("failed to read file");
    checkLine(file_lines[file_count], line.text());
    const second = other.inner.takeDelimiter('\n') catch @panic("failed to read alias");
    checkLine(file_lines[file_count], second orelse @panic("missing line"));
    file_count += 1;
}

fn checkView(item: ReadError![]const u8) void {
    if (view_error != null) @panic("item after terminal error");
    const view = item catch |err| {
        view_error = err;
        return;
    };
    checkLine(file_lines[file_count], view);
    file_count += 1;
}

fn first(item: ReadError!z.Line(5)) u8 {
    const line = item catch @panic("failed to read stdin");
    checkLine("first", line.text());
    return 1;
}

var stdin_count: u8 = 0;
fn count(n: u8) void {
    stdin_count += n;
}

var shared: std.Io.File.Reader = undefined;
fn next(item: ReadError![]const u8) u8 {
    checkLine(if (stdin_count == 1) "second" else "third", item catch @panic("failed to resume stdin"));
    return 1;
}

pub fn main(context: std.process.Init) !void {
    try automatic(context);
    var stream: app.Stream(u8) = .empty;
    try std.testing.expectError(error.MissingProcessInit, stream.init());

    const io = z.ext.io;
    const log = .{ process, io.file(Log, path) };
    const file = z.core.provide(z.ops.forEach(checkFile), .{
        log, io.reader(io.File(Log), 2), io.reader(io.File(Log), 5).as(Second),
    });
    try z.main(file, io.lines(Input, 4))(context);
    try std.testing.expectEqual(2, file_count);

    // "abc\n" needs four bytes for LF. The final "abcd" needs five to see EOF.
    inline for (.{ 3, 4, 5 }, 0..) |size, expected_count| {
        file_count = 0;
        view_error = null;
        const views = z.provide(z.forEach(checkView), .{ log, z.reader(z.File(Log), size) });
        try z.main(views, z.lineViews(Input))(context);
        try std.testing.expectEqual(expected_count, file_count);
        const expected_error: ?ReadError = if (size == 5) null else error.StreamTooLong;
        try std.testing.expectEqual(expected_error, view_error);
    }

    // A one-byte buffer leaves the second line on the handle after .done.
    const prefix = z.provide(.{ z.map(first), z.take(1), z.forEach(count) }, .{
        process, z.stdin(Log), z.reader(z.File(Log), 1),
    });
    try z.main(prefix, z.lines(Input, 5))(context);
    try std.testing.expectEqual(1, stdin_count);

    z.process.install(context);
    defer z.process.uninstall();
    // With read-ahead, share the caller's reader so buffered bytes survive .done.
    var buffer: [8192]u8 = undefined;
    shared = std.Io.File.stdin().readerStreaming(context.io, &buffer);
    const rest = z.provide(.{ z.map(next), z.take(1), z.forEach(count) }, .{
        z.value(Input{ .inner = &shared.interface }),
    });
    try z.run(rest, z.lineViews(Input));
    try std.testing.expectEqual(2, stdin_count);
    try z.run(rest, z.lineViews(Input));
    try std.testing.expectEqual(3, stdin_count);

    var input = try stream.init();
    defer input.deinit();
    _ = input.push(1);
    try std.testing.expectEqual(43, sum);
}
