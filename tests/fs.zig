//! Directories as sources: `zrx.ext.fs`.
//!
//! The order of a listing is the system's, so nothing here expects one:
//! what was seen is compared as a set, or the tree is a chain, in which
//! every directory holds one entry and there is only one order.
const std = @import("std");
const builtin = @import("builtin");
const zrx = @import("zrx");
const support = @import("support.zig");
const fs = zrx.ext.fs;

const Io = std.Io;
const Dir = Io.Dir;
const Kind = Io.File.Kind;
const sep = std.fs.path.sep_str;

const program = zrx.program;
const pipe = zrx.pipe;
const fromSlice = zrx.fromSlice;
const map = zrx.map;
const filter = zrx.filter;
const take = zrx.take;
const fold = zrx.fold;
const queue = zrx.queue;
const each = zrx.each;
const attempt = zrx.attempt;
const forEach = zrx.forEach;
const compose = zrx.compose;
const field = zrx.field;
const eq = zrx.eq;

const io = std.testing.io;

/// A temporary directory, and the path that opens it from where the tests
/// run: that is what the sources are given.
const Tree = struct {
    tmp: std.testing.TmpDir,
    path_bytes: [path_len]u8,

    const prefix = ".zig-cache" ++ sep ++ "tmp" ++ sep;
    /// Known at compile time, so that a test can choose a bound a path just fits.
    const path_len = prefix.len + @typeInfo(@FieldType(std.testing.TmpDir, "sub_path")).array.len;

    fn init() Tree {
        var tree: Tree = .{ .tmp = std.testing.tmpDir(.{}), .path_bytes = undefined };
        @memcpy(tree.path_bytes[0..prefix.len], prefix);
        @memcpy(tree.path_bytes[prefix.len..], &tree.tmp.sub_path);
        return tree;
    }

    fn deinit(tree: *Tree) void {
        tree.tmp.cleanup();
    }

    fn path(tree: *const Tree) []const u8 {
        return &tree.path_bytes;
    }

    /// The path of the tree with `rest` after it.
    fn with(tree: *const Tree, comptime rest: []const u8) [path_len + rest.len]u8 {
        var out: [path_len + rest.len]u8 = undefined;
        @memcpy(out[0..path_len], &tree.path_bytes);
        @memcpy(out[path_len..], rest);
        return out;
    }

    fn dir(tree: *const Tree, sub_path: []const u8) !void {
        try tree.tmp.dir.createDirPath(io, sub_path);
    }

    fn file(tree: *const Tree, sub_path: []const u8) !void {
        try tree.tmp.dir.writeFile(io, .{ .sub_path = sub_path, .data = "" });
    }
};

const max_path = Tree.path_len + 64;
/// More directories than any tree here has one inside the other.
const max_depth = 8;
const Entry = fs.Entry(max_path);

/// What a run delivered, to be compared without regard to order.
fn Seen(comptime T: type) type {
    return struct {
        log: support.Recorder(T) = .{},

        fn note(seen: *@This(), entry: T) void {
            seen.log.add(entry);
        }

        /// The path of an entry below the directory the source was given.
        fn below(tree: *const Tree, entry: *const T) ![]const u8 {
            const text = entry.path.text();
            try std.testing.expectStringStartsWith(text, tree.path());
            try std.testing.expectStringStartsWith(text[Tree.path_len..], sep);
            return text[Tree.path_len + sep.len ..];
        }

        /// Exactly these entries were seen, each once, in any order.
        fn expect(seen: *const @This(), tree: *const Tree, expected: []const struct { []const u8, Kind }) !void {
            try std.testing.expectEqual(expected.len, seen.log.len);
            for (expected) |wanted| {
                var found: usize = 0;
                for (seen.log.slice()) |*entry| {
                    if (!std.mem.eql(u8, wanted[0], try below(tree, entry))) continue;
                    try std.testing.expectEqual(wanted[1], entry.kind);
                    found += 1;
                }
                try std.testing.expectEqual(1, found);
            }
        }
    };
}

/// `std.testing.io`, counting the directories a run opens and closes, and
/// able to stand in for a file system that is not at hand.
const Dirs = struct {
    var vtable: Io.VTable = undefined;
    var inner: Io = undefined;
    var options: Options = .{};
    var opened: std.atomic.Value(usize) = .init(0);
    /// How many times a directory was asked to be opened, opened or not.
    var asked: std.atomic.Value(usize) = .init(0);
    var closed: std.atomic.Value(usize) = .init(0);
    /// How many times a listing was asked for its next entry.
    var reads: std.atomic.Value(usize) = .init(0);

    const Options = struct {
        /// The name of a directory that cannot be opened.
        refused: ?[]const u8 = null,
        /// A listing does not say what kind an entry is, as on some file systems.
        kinds_unknown: bool = false,
        /// A listing never ends: it holds the file `x` again and again.
        endless: bool = false,
        /// A listing calls a symbolic link a directory, as it would have
        /// been right to before the one was put in the place of the other.
        links_as_directories: bool = false,
    };

    fn init(given: Options) Io {
        inner = io;
        options = given;
        opened.store(0, .monotonic);
        asked.store(0, .monotonic);
        closed.store(0, .monotonic);
        reads.store(0, .monotonic);
        vtable = inner.vtable.*;
        vtable.dirOpenDir = open;
        vtable.dirClose = close;
        vtable.dirRead = read;
        return .{ .userdata = inner.userdata, .vtable = &vtable };
    }

    fn open(userdata: ?*anyopaque, dir: Dir, sub_path: []const u8, given: Dir.OpenOptions) Dir.OpenError!Dir {
        _ = asked.fetchAdd(1, .monotonic);
        if (options.refused) |name| if (std.mem.eql(u8, name, std.fs.path.basename(sub_path))) return error.AccessDenied;
        const result = try inner.vtable.dirOpenDir(userdata, dir, sub_path, given);
        _ = opened.fetchAdd(1, .monotonic);
        return result;
    }

    fn close(userdata: ?*anyopaque, dirs: []const Dir) void {
        _ = closed.fetchAdd(dirs.len, .monotonic);
        inner.vtable.dirClose(userdata, dirs);
    }

    fn read(userdata: ?*anyopaque, reader: *Dir.Reader, buffer: []Dir.Entry) Dir.Reader.Error!usize {
        _ = reads.fetchAdd(1, .monotonic);
        if (options.endless) {
            buffer[0] = .{ .name = "x", .kind = .file, .inode = 0 };
            return 1;
        }
        const count = try inner.vtable.dirRead(userdata, reader, buffer);
        if (options.kinds_unknown) for (buffer[0..count]) |*entry| {
            entry.kind = .unknown;
        };
        if (options.links_as_directories) for (buffer[0..count]) |*entry| {
            if (entry.kind == .sym_link) entry.kind = .directory;
        };
        return count;
    }

    /// The run opened this many directories and has closed every one.
    fn expectClosed(count: usize) !void {
        try std.testing.expectEqual(count, opened.load(.monotonic));
        try std.testing.expectEqual(count, closed.load(.monotonic));
    }
};

const note = Seen(Entry).note;
const isFile = compose(.{ field(.kind), eq(.file) });
const isDirectory = compose(.{ field(.kind), eq(.directory) });

// ---------------------------------------------------------------------------
// entries
// ---------------------------------------------------------------------------

test "an empty directory has no entries" {
    var tree: Tree = .init();
    defer tree.deinit();
    var seen: Seen(Entry) = .{};
    const counting = Dirs.init(.{});
    try support.run(program(fs.entries(tree.path(), max_path), .{forEach(note)}), .{ counting, &seen });
    try seen.expect(&tree, &.{});
    try support.run(program(fs.walk(tree.path(), max_path, max_depth), .{forEach(note)}), .{ counting, &seen });
    try seen.expect(&tree, &.{});
    try Dirs.expectClosed(2);
}

test "entries are those of the one directory, each with its kind" {
    var tree: Tree = .init();
    defer tree.deinit();
    try tree.file("a.txt");
    try tree.file("b.txt");
    try tree.dir("sub");
    try tree.file("sub/inner.txt");

    var seen: Seen(Entry) = .{};
    try support.run(program(fs.entries(tree.path(), max_path), .{forEach(note)}), .{ Dirs.init(.{}), &seen });
    try seen.expect(&tree, &.{ .{ "a.txt", .file }, .{ "b.txt", .file }, .{ "sub", .directory } });
    try Dirs.expectClosed(1);
}

test "a filter on the kind keeps files, and an entry says its name" {
    var tree: Tree = .init();
    defer tree.deinit();
    try tree.file("a.txt");
    try tree.dir("sub");
    try tree.file("sub/inner.txt");

    var files: Seen(Entry) = .{};
    try support.run(program(fs.walk(tree.path(), max_path, max_depth), .{ filter(isFile), forEach(note) }), .{ io, &files });
    try files.expect(&tree, &.{ .{ "a.txt", .file }, .{ "sub" ++ sep ++ "inner.txt", .file } });
    for (files.log.slice()) |*entry| {
        const name = entry.name();
        try std.testing.expect(std.mem.eql(u8, name, "a.txt") or std.mem.eql(u8, name, "inner.txt"));
    }

    var directories: Seen(Entry) = .{};
    try support.run(program(fs.walk(tree.path(), max_path, max_depth), .{ filter(isDirectory), forEach(note) }), .{ io, &directories });
    try directories.expect(&tree, &.{.{ "sub", .directory }});
}

test "a directory given with its separator is not given a second one" {
    var tree: Tree = .init();
    defer tree.deinit();
    try tree.file("a.txt");

    const given = tree.with(sep);
    var seen: Seen(Entry) = .{};
    try support.run(program(fs.entries(&given, max_path), .{forEach(note)}), .{ io, &seen });
    try seen.expect(&tree, &.{.{ "a.txt", .file }});
}

test "a directory that is not there fails the run with what the system said" {
    var tree: Tree = .init();
    defer tree.deinit();
    const missing = tree.with(sep ++ "missing");

    var seen: Seen(Entry) = .{};
    const counting = Dirs.init(.{});
    try std.testing.expectError(error.FileNotFound, support.run(program(fs.entries(&missing, max_path), .{forEach(note)}), .{ counting, &seen }));
    try std.testing.expectError(error.FileNotFound, support.run(program(fs.walk(&missing, max_path, max_depth), .{forEach(note)}), .{ counting, &seen }));
    try seen.expect(&tree, &.{});
    try Dirs.expectClosed(0);
}

test "a source keeps the path it was given" {
    var tree: Tree = .init();
    defer tree.deinit();
    try tree.file("a.txt");

    var given = tree.path_bytes;
    const listed = program(fs.entries(&given, max_path), .{forEach(note)});
    const walked = program(fs.walk(&given, max_path, max_depth), .{forEach(note)});
    @memset(&given, '?');

    var seen: Seen(Entry) = .{};
    try support.run(listed, .{ io, &seen });
    try support.run(walked, .{ io, &seen });
    try std.testing.expectEqual(2, seen.log.len);
    for (seen.log.slice()) |*entry| try std.testing.expectEqualStrings("a.txt", try Seen(Entry).below(&tree, entry));
}

// ---------------------------------------------------------------------------
// walk
// ---------------------------------------------------------------------------

/// A tree with files and directories on three levels, an empty directory among them.
const nested = [_]struct { []const u8, Kind }{
    .{ "top.txt", .file },
    .{ "empty", .directory },
    .{ "a", .directory },
    .{ "a" ++ sep ++ "one.txt", .file },
    .{ "a" ++ sep ++ "two.txt", .file },
    .{ "a" ++ sep ++ "b", .directory },
    .{ "a" ++ sep ++ "b" ++ sep ++ "deep.txt", .file },
    .{ "c", .directory },
    .{ "c" ++ sep ++ "three.txt", .file },
};

fn plant(tree: *const Tree) !void {
    for (nested) |entry| if (entry[1] == .directory) try tree.dir(entry[0]);
    for (nested) |entry| if (entry[1] == .file) try tree.file(entry[0]);
}

test "walk gives every entry under a directory, however deep" {
    var tree: Tree = .init();
    defer tree.deinit();
    try plant(&tree);

    var seen: Seen(Entry) = .{};
    try support.run(program(fs.walk(tree.path(), max_path, max_depth), .{forEach(note)}), .{ Dirs.init(.{}), &seen });
    try seen.expect(&tree, &nested);
    // The directory itself and the four below it.
    try Dirs.expectClosed(5);
}

test "walk gives a directory before what is in it" {
    var tree: Tree = .init();
    defer tree.deinit();
    try plant(&tree);

    var seen: Seen(Entry) = .{};
    try support.run(program(fs.walk(tree.path(), max_path, max_depth), .{forEach(note)}), .{ io, &seen });
    for (seen.log.slice(), 0..) |*entry, at| {
        const parent = std.fs.path.dirname(entry.path.text()).?;
        if (std.mem.eql(u8, parent, tree.path())) continue;
        var before = false;
        for (seen.log.slice()[0..at]) |*earlier| {
            if (std.mem.eql(u8, earlier.path.text(), parent)) before = true;
        }
        try std.testing.expect(before);
    }
}

test "an entry holds its path across a queue" {
    var tree: Tree = .init();
    defer tree.deinit();
    try plant(&tree);

    var seen: Seen(Entry) = .{};
    try support.run(program(fs.walk(tree.path(), max_path, max_depth), .{ queue(2), forEach(note) }), .{ io, &seen });
    try seen.expect(&tree, &nested);
}

test "a listing that does not say what an entry is does not hide a directory" {
    var tree: Tree = .init();
    defer tree.deinit();
    try plant(&tree);

    var seen: Seen(Entry) = .{};
    const silent = Dirs.init(.{ .kinds_unknown = true });
    try support.run(program(fs.walk(tree.path(), max_path, max_depth), .{forEach(note)}), .{ silent, &seen });
    try seen.expect(&tree, &nested);

    var top: Seen(Entry) = .{};
    try support.run(program(fs.entries(tree.path(), max_path), .{forEach(note)}), .{ silent, &top });
    try top.expect(&tree, &.{ .{ "top.txt", .file }, .{ "empty", .directory }, .{ "a", .directory }, .{ "c", .directory } });
}

test "a symbolic link is an entry and is not followed" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var tree: Tree = .init();
    defer tree.deinit();
    try tree.dir("real");
    try tree.file("real/inner.txt");
    try tree.tmp.dir.symLink(io, "real", "link", .{ .is_directory = true });
    // A link to the directory it is in would never end if it were followed.
    try tree.tmp.dir.symLink(io, ".", "real/around", .{ .is_directory = true });
    try tree.tmp.dir.symLink(io, "nowhere", "dangling", .{});

    const expected = [_]struct { []const u8, Kind }{
        .{ "real", .directory },
        .{ "real" ++ sep ++ "inner.txt", .file },
        .{ "real" ++ sep ++ "around", .sym_link },
        .{ "link", .sym_link },
        .{ "dangling", .sym_link },
    };
    inline for (.{ false, true }) |kinds_unknown| {
        var seen: Seen(Entry) = .{};
        const counting = Dirs.init(.{ .kinds_unknown = kinds_unknown });
        try support.run(program(fs.walk(tree.path(), max_path, max_depth), .{forEach(note)}), .{ counting, &seen });
        try seen.expect(&tree, &expected);
        try Dirs.expectClosed(2);
    }
}

test "a directory that has become a symbolic link fails the walk and is not gone into" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var tree: Tree = .init();
    defer tree.deinit();
    try tree.dir("real");
    try tree.file("real/inner.txt");
    try tree.tmp.dir.symLink(io, "real", "link", .{ .is_directory = true });

    var seen: Seen(Entry) = .{};
    const counting = Dirs.init(.{ .links_as_directories = true });
    const result = support.run(program(fs.walk(tree.path(), max_path, max_depth), .{ filter(isFile), forEach(note) }), .{ counting, &seen });
    // Which of the two is the system's choice.
    if (result) |_| return error.FollowedLink else |err| switch (err) {
        error.SymLinkLoop, error.NotDir => {},
        else => return err,
    }
    // Before or after `real`, as the listing has it: never twice.
    try std.testing.expect(seen.log.len <= 1);
    try std.testing.expectEqual(Dirs.opened.load(.monotonic), Dirs.closed.load(.monotonic));
}

test "the directory a walk is given may be a symbolic link" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var tree: Tree = .init();
    defer tree.deinit();
    try tree.dir("real");
    try tree.file("real/inner.txt");
    try tree.tmp.dir.symLink(io, "real", "link", .{ .is_directory = true });

    const given = tree.with(sep ++ "link");
    var seen: Seen(Entry) = .{};
    try support.run(program(fs.walk(&given, max_path, max_depth), .{forEach(note)}), .{ io, &seen });
    try seen.expect(&tree, &.{.{ "link" ++ sep ++ "inner.txt", .file }});
}

// ---------------------------------------------------------------------------
// stopping
// ---------------------------------------------------------------------------

/// Directories that hold one entry each, so that there is one order to walk them in.
const chain = "a" ++ sep ++ "b" ++ sep ++ "c" ++ sep ++ "d";

/// What a walk of the chain gives, in the order it gives it.
const chained = [_]struct { []const u8, Kind }{
    .{ "a", .directory },
    .{ "a" ++ sep ++ "b", .directory },
    .{ "a" ++ sep ++ "b" ++ sep ++ "c", .directory },
    .{ chain, .directory },
    .{ chain ++ sep ++ "end.txt", .file },
};

fn plantChain(tree: *const Tree) !void {
    try tree.dir(chain);
    try tree.file(chain ++ sep ++ "end.txt");
}

test "a pipe that is done ends the walk, and every directory it was in is closed" {
    var tree: Tree = .init();
    defer tree.deinit();
    try plantChain(&tree);

    inline for (.{ 1, 2, 3, 5 }) |count| {
        var seen: Seen(Entry) = .{};
        try support.run(program(fs.walk(tree.path(), max_path, max_depth), .{ take(count), forEach(note) }), .{ Dirs.init(.{}), &seen });
        try seen.expect(&tree, chained[0..count]);
        // A directory is an item before it is opened: the one the pipe was
        // done with has not been.
        try Dirs.expectClosed(count);
        // Nor was anything read after it.
        try std.testing.expectEqual(count, Dirs.reads.load(.monotonic));
    }
}

test "a pipe that is done ends the entries of a directory" {
    var tree: Tree = .init();
    defer tree.deinit();
    try plant(&tree);

    var seen: Seen(Entry) = .{};
    try support.run(program(fs.entries(tree.path(), max_path), .{ take(2), forEach(note) }), .{ Dirs.init(.{}), &seen });
    try std.testing.expectEqual(2, seen.log.len);
    try std.testing.expectEqual(2, Dirs.reads.load(.monotonic));
    try Dirs.expectClosed(1);
}

const Passed = struct { count: usize = 0 };

/// True for the first entry alone: after it, no push tells the source anything.
fn firstOnly(passed: *Passed, _: Entry) bool {
    passed.count += 1;
    return passed.count == 1;
}

test "a source nothing more is wanted of ends without a push to tell it so" {
    var tree: Tree = .init();
    defer tree.deinit();
    try tree.dir("sub");

    // Neither listing ends, and the filter lets nothing through after the
    // first entry: only the signal of the run ends these sources.
    const endless = Dirs.init(.{ .endless = true });
    const once = pipe(.{ filter(firstOnly), queue(1), take(1), forEach(note) });
    {
        var seen: Seen(Entry) = .{};
        var passed: Passed = .{};
        try support.run(program(fs.entries(tree.path(), max_path), once), .{ endless, &seen, &passed });
        try seen.expect(&tree, &.{.{ "x", .file }});
    }
    {
        var seen: Seen(Entry) = .{};
        var passed: Passed = .{};
        try support.run(program(fs.walk(tree.path(), max_path, max_depth), once), .{ endless, &seen, &passed });
        try seen.expect(&tree, &.{.{ "x", .file }});
    }
}

// ---------------------------------------------------------------------------
// what fails
// ---------------------------------------------------------------------------

fn entriesOf(path: []const u8, comptime max_path_bytes: usize) fs.Entries(max_path_bytes) {
    return fs.entries(path, max_path_bytes);
}

fn walkOf(path: []const u8, comptime max_path_bytes: usize) fs.Walk(max_path_bytes, max_depth) {
    return fs.walk(path, max_path_bytes, max_depth);
}

test "a path that just fits is given, and one byte more fails the run" {
    var tree: Tree = .init();
    defer tree.deinit();
    try tree.file("abcd");

    const fits = Tree.path_len + sep.len + "abcd".len;
    inline for (.{ entriesOf, walkOf }) |source| {
        var seen: Seen(fs.Entry(fits)) = .{};
        try support.run(program(source(tree.path(), fits), .{forEach(Seen(fs.Entry(fits)).note)}), .{ io, &seen });
        try seen.expect(&tree, &.{.{ "abcd", .file }});

        var none: Seen(fs.Entry(fits - 1)) = .{};
        const counting = Dirs.init(.{});
        try std.testing.expectError(
            error.PathTooLong,
            support.run(program(source(tree.path(), fits - 1), .{forEach(Seen(fs.Entry(fits - 1)).note)}), .{ counting, &none }),
        );
        try none.expect(&tree, &.{});
        try Dirs.expectClosed(1);
    }
}

test "a path too long further down fails the walk after what fitted" {
    var tree: Tree = .init();
    defer tree.deinit();
    try plantChain(&tree);

    // Room for `a/b/c` and no more.
    const bound = Tree.path_len + sep.len + "a/b/c".len;
    var seen: Seen(fs.Entry(bound)) = .{};
    const counting = Dirs.init(.{});
    try std.testing.expectError(
        error.PathTooLong,
        support.run(program(fs.walk(tree.path(), bound, max_depth), .{forEach(Seen(fs.Entry(bound)).note)}), .{ counting, &seen }),
    );
    try seen.expect(&tree, chained[0..3]);
    try Dirs.expectClosed(4);
}

test "a directory whose own path is too long fails the run before it is opened" {
    var tree: Tree = .init();
    defer tree.deinit();

    var seen: Seen(fs.Entry(Tree.path_len - 1)) = .{};
    const noteShort = Seen(fs.Entry(Tree.path_len - 1)).note;
    const counting = Dirs.init(.{});
    try std.testing.expectError(
        error.PathTooLong,
        support.run(program(fs.entries(tree.path(), Tree.path_len - 1), .{forEach(noteShort)}), .{ counting, &seen }),
    );
    try std.testing.expectError(
        error.PathTooLong,
        support.run(program(fs.walk(tree.path(), Tree.path_len - 1, max_depth), .{forEach(noteShort)}), .{ counting, &seen }),
    );
    try Dirs.expectClosed(0);
}

/// Room for the path of an entry as long as the system opens, and more.
const longest = std.fs.max_path_bytes;
/// What a path the system opens has room for after the tree's own path.
const room = longest - 1 - Tree.path_len;
/// Directory names half as long as a name may be, so that the file at the
/// bottom can have one byte more than the room left for it.
const long_name = std.fs.max_name_bytes / 2;
/// As many such directories one inside the other as leave room for a
/// separator and a name of a byte or more.
const long_levels = (room - 2) / (long_name + 1);
/// The name of the file whose path is the longest the system opens.
const last_name = room - long_levels * (long_name + 1) - 1;

/// The shortest path the system does not open. Windows counts a path in
/// units of UTF-16, of which it opens `PATH_MAX_WIDE`: a path of
/// `max_path_bytes` there is three times as long, and the program that holds
/// it overran the stack of a test.
const too_long = if (builtin.os.tag == .windows) std.os.windows.PATH_MAX_WIDE + 1 else longest;

test "a directory the system would not open by its path fails the run before it is asked to open" {
    // On Windows `std` converts the path to UTF-16 in a buffer it does not
    // check first; elsewhere it refuses the path itself, so what shows the
    // source asks first is that nothing was asked to open.
    const path: [too_long]u8 = @splat('a');
    var seen: Seen(fs.Entry(too_long)) = .{};
    const noteTooLong = Seen(fs.Entry(too_long)).note;
    const counting = Dirs.init(.{});
    try std.testing.expectError(
        error.NameTooLong,
        support.run(program(fs.entries(&path, too_long), .{forEach(noteTooLong)}), .{ counting, &seen }),
    );
    try std.testing.expectError(
        error.NameTooLong,
        support.run(program(fs.walk(&path, too_long, max_depth), .{forEach(noteTooLong)}), .{ counting, &seen }),
    );
    try std.testing.expectEqual(0, Dirs.asked.load(.monotonic));
}

/// What a handler was given, and how much of it it could open.
const Reopened = struct { given: usize = 0, opened: usize = 0 };

/// Opens what an entry names from where the source was run, as the guide
/// says a handler may.
fn reopen(dirs: Io, reopened: *Reopened, entry: fs.Entry(longest)) !void {
    reopened.given += 1;
    const text = entry.path.text();
    if (entry.kind == .directory) (try Dir.cwd().openDir(dirs, text, .{})).close(dirs) else (try Dir.cwd().openFile(dirs, text, .{})).close(dirs);
    reopened.opened += 1;
}

test "an entry the system would not open by its path fails the run, and every one given before it opens" {
    // Windows counts a path in UTF-16, and this tree is longer than it opens.
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var tree: Tree = .init();
    defer tree.deinit();

    // The directory at the bottom, below the tree and then from where the
    // tests run, and the file in it, one byte short of a path the system
    // does not open.
    var below: [room]u8 = undefined;
    var len: usize = 0;
    for (0..long_levels) |level| {
        if (level != 0) {
            below[len] = sep[0];
            len += 1;
        }
        @memset(below[len..][0..long_name], 'd');
        len += long_name;
    }
    try tree.dir(below[0..len]);
    const bottom = len;
    below[len] = sep[0];
    @memset(below[len + 1 ..][0 .. last_name + 1], 'f');
    var bottom_path: [Tree.path_len + 1 + room]u8 = undefined;
    @memcpy(bottom_path[0..Tree.path_len], tree.path());
    bottom_path[Tree.path_len] = sep[0];
    @memcpy(bottom_path[Tree.path_len + 1 ..][0..bottom], below[0..bottom]);
    const bottom_dir = bottom_path[0 .. Tree.path_len + 1 + bottom];

    const walked = program(fs.walk(tree.path(), longest, long_levels + 1), .{forEach(reopen)});
    const listed = program(fs.entries(bottom_dir, longest), .{forEach(reopen)});

    // The longest path the system opens is given, and it opens.
    try tree.file(below[0 .. bottom + 1 + last_name]);
    {
        var reopened: Reopened = .{};
        try support.run(walked, .{ Dirs.init(.{}), &reopened });
        try std.testing.expectEqual(Reopened{ .given = long_levels + 1, .opened = long_levels + 1 }, reopened);
        try std.testing.expectEqual(Dirs.opened.load(.monotonic), Dirs.closed.load(.monotonic));
    }
    {
        var reopened: Reopened = .{};
        try support.run(listed, .{ io, &reopened });
        try std.testing.expectEqual(Reopened{ .given = 1, .opened = 1 }, reopened);
    }

    // One byte more, and it is not given: the walk got there one directory
    // at a time, but its path would not open.
    try tree.tmp.dir.deleteFile(io, below[0 .. bottom + 1 + last_name]);
    try tree.file(below[0 .. bottom + 1 + last_name + 1]);
    {
        var reopened: Reopened = .{};
        try std.testing.expectError(error.NameTooLong, support.run(walked, .{ Dirs.init(.{}), &reopened }));
        try std.testing.expectEqual(Reopened{ .given = long_levels, .opened = long_levels }, reopened);
        try std.testing.expectEqual(Dirs.opened.load(.monotonic), Dirs.closed.load(.monotonic));
    }
    {
        var reopened: Reopened = .{};
        try std.testing.expectError(error.NameTooLong, support.run(listed, .{ io, &reopened }));
        try std.testing.expectEqual(Reopened{}, reopened);
    }
}

test "a directory that cannot be opened fails the walk, after it was given as an entry" {
    var tree: Tree = .init();
    defer tree.deinit();
    try plantChain(&tree);

    var seen: Seen(Entry) = .{};
    const counting = Dirs.init(.{ .refused = "c" });
    try std.testing.expectError(
        error.AccessDenied,
        support.run(program(fs.walk(tree.path(), max_path, max_depth), .{forEach(note)}), .{ counting, &seen }),
    );
    try seen.expect(&tree, chained[0..3]);
    try Dirs.expectClosed(3);
}

/// The chain is five directories one inside the other, the one given included.
const chain_depth = 5;

test "a tree as deep as the walk has room for is walked whole" {
    var tree: Tree = .init();
    defer tree.deinit();
    try plantChain(&tree);

    var seen: Seen(Entry) = .{};
    try support.run(program(fs.walk(tree.path(), max_path, chain_depth), .{forEach(note)}), .{ Dirs.init(.{}), &seen });
    try seen.expect(&tree, &chained);
    try Dirs.expectClosed(chain_depth);
}

test "a directory one deeper than the walk has room for fails the run, after it was given as an entry" {
    var tree: Tree = .init();
    defer tree.deinit();
    try plantChain(&tree);

    inline for (1..chain_depth) |depth| {
        var seen: Seen(Entry) = .{};
        const counting = Dirs.init(.{});
        try std.testing.expectError(
            error.TooDeep,
            support.run(program(fs.walk(tree.path(), max_path, depth), .{forEach(note)}), .{ counting, &seen }),
        );
        // The directory there was no room for is the last entry, and was not opened.
        try seen.expect(&tree, chained[0..depth]);
        try Dirs.expectClosed(depth);
    }
}

test "a walk of depth 1 lists a directory that holds no other" {
    var tree: Tree = .init();
    defer tree.deinit();
    try tree.file("a.txt");
    try tree.file("b.txt");

    var seen: Seen(Entry) = .{};
    try support.run(program(fs.walk(tree.path(), max_path, 1), .{forEach(note)}), .{ Dirs.init(.{}), &seen });
    try seen.expect(&tree, &.{ .{ "a.txt", .file }, .{ "b.txt", .file } });
    try Dirs.expectClosed(1);
}

test "a pipe that is done with a directory too deep to go into does not fail" {
    var tree: Tree = .init();
    defer tree.deinit();
    try plantChain(&tree);

    var seen: Seen(Entry) = .{};
    try support.run(program(fs.walk(tree.path(), max_path, 2), .{ take(2), forEach(note) }), .{ Dirs.init(.{}), &seen });
    try seen.expect(&tree, chained[0..2]);
    try Dirs.expectClosed(2);
}

test "room for depth is not used up by directories the walk has left" {
    var tree: Tree = .init();
    defer tree.deinit();
    try plant(&tree);
    try tree.dir("d/e");
    try tree.dir("f/g");

    // Many directories, never more than three one inside the other.
    var seen: Seen(Entry) = .{};
    try support.run(program(fs.walk(tree.path(), max_path, 3), .{ filter(isFile), forEach(note) }), .{ Dirs.init(.{}), &seen });
    try std.testing.expectEqual(5, seen.log.len);
    try Dirs.expectClosed(9);
}

// ---------------------------------------------------------------------------
// one directory for one item
// ---------------------------------------------------------------------------

fn listing(path: []const u8) fs.Entries(max_path) {
    return fs.entries(path, max_path);
}

fn under(path: []const u8) fs.Walk(max_path, max_depth) {
    return fs.walk(path, max_path, max_depth);
}

fn tally(sum: usize, _: Entry) usize {
    return sum + 1;
}

/// How many entries a directory has, or that it could not be listed.
const Counted = struct { path: []const u8, entries: ?usize };

fn counted(directory: zrx.Tagged([]const u8, usize)) Counted {
    return .{ .path = directory.source, .entries = directory.item };
}

fn unlisted(failure: zrx.Failed(error{FileNotFound}, []const u8)) Counted {
    return .{ .path = failure.item, .entries = null };
}

test "a directory listed for one item fails that item, which an error path takes" {
    var tree: Tree = .init();
    defer tree.deinit();
    try plant(&tree);

    const a = tree.with(sep ++ "a");
    const missing = tree.with(sep ++ "missing");
    const c = tree.with(sep ++ "c");
    const paths = [_][]const u8{ &a, &missing, &c };
    inline for (.{ .{ listing, 3 }, .{ under, 4 } }) |case| {
        const sized = pipe(.{
            each(case[0], .{fold(@as(usize, 0), tally)}),
            map(counted),
        });
        var seen: support.Recorder(Counted) = .{};
        try support.run(program(fromSlice(&paths), .{
            attempt(sized, error{FileNotFound}, .{map(unlisted)}),
            forEach(support.record(Counted)),
        }), .{ Dirs.init(.{}), &seen });
        try std.testing.expectEqual(3, seen.len);
        try std.testing.expectEqual(case[1], seen.items[0].entries);
        try std.testing.expectEqual(null, seen.items[1].entries);
        try std.testing.expectEqualStrings(paths[1], seen.items[1].path);
        try std.testing.expectEqual(1, seen.items[2].entries);
        try std.testing.expectEqual(Dirs.opened.load(.monotonic), Dirs.closed.load(.monotonic));
    }
}

fn listingOf(directory: Entry) fs.Entries(max_path) {
    return fs.entries(directory.path.text(), max_path);
}

fn underOf(directory: Entry) fs.Walk(max_path, max_depth) {
    return fs.walk(directory.path.text(), max_path, max_depth);
}

/// How many entries a directory of a walk has, or that it could not be opened.
const Sized = struct { directory: Entry, entries: ?usize };

fn sizedOf(directory: zrx.Tagged(Entry, usize)) Sized {
    return .{ .directory = directory.source, .entries = directory.item };
}

fn refused(failure: zrx.Failed(error{AccessDenied}, Entry)) Sized {
    return .{ .directory = failure.item, .entries = null };
}

test "the directories among the entries are listed each as an item, and one that cannot be is that item's failure" {
    var tree: Tree = .init();
    defer tree.deinit();
    try plant(&tree);

    inline for (.{ .{ listingOf, 3 }, .{ underOf, 4 } }) |case| {
        const sized = pipe(.{
            each(case[0], .{fold(@as(usize, 0), tally)}),
            map(sizedOf),
        });
        var seen: support.Recorder(Sized) = .{};
        try support.run(program(fs.entries(tree.path(), max_path), .{
            filter(isDirectory),
            attempt(sized, error{AccessDenied}, .{map(refused)}),
            forEach(support.record(Sized)),
        }), .{ Dirs.init(.{ .refused = "c" }), &seen });

        try std.testing.expectEqual(3, seen.len);
        for (seen.slice()) |*sized_directory| {
            const expected: ?usize = if (std.mem.eql(u8, sized_directory.directory.name(), "a"))
                case[1]
            else if (std.mem.eql(u8, sized_directory.directory.name(), "empty"))
                0
            else
                null;
            try std.testing.expectEqual(expected, sized_directory.entries);
        }
        try std.testing.expectEqual(Dirs.opened.load(.monotonic), Dirs.closed.load(.monotonic));
    }
}

// ---------------------------------------------------------------------------
// joining a name to a directory's path
// ---------------------------------------------------------------------------

/// The path of `name` in the directory `directory`, by the path rules of `rules`.
fn joined(comptime rules: std.fs.path.PathType, directory: []const u8, name: []const u8) !zrx.Line(64) {
    var path: zrx.Line(64) = try .from(directory);
    try fs.joinAs(rules, 64, &path, directory.len, name);
    return path;
}

fn expectJoined(comptime rules: std.fs.path.PathType, expected: []const u8, directory: []const u8, name: []const u8) !void {
    const path = try joined(rules, directory, name);
    try std.testing.expectEqualStrings(expected, path.text());
}

test "a name joined to a drive without a directory stays in that drive's current directory" {
    // `C:` is the directory the process is in on drive C, and `C:\child` is
    // not in it: that is in the root of the drive.
    try expectJoined(.windows, "C:child", "C:", "child");
    try expectJoined(.windows, "c:child", "c:", "child");
    // A drive need not be a letter of one byte.
    try expectJoined(.windows, "\u{20AC}:child", "\u{20AC}:", "child");
    // The same further down: the name of a directory in it is joined as any other.
    try expectJoined(.windows, "C:child\\below", "C:child", "below");
    try expectJoined(.windows, "C:.\\child", "C:.", "child");
}

test "a name is joined with one separator, and with none after one" {
    try expectJoined(.windows, "C:\\child", "C:\\", "child");
    try expectJoined(.windows, "C:/child", "C:/", "child");
    try expectJoined(.windows, "C:\\dir\\child", "C:\\dir", "child");
    try expectJoined(.windows, "dir/child", "dir/", "child");
    try expectJoined(.windows, "dir\\child", "dir", "child");
    try expectJoined(.windows, ".\\child", ".", "child");
    try expectJoined(.posix, "dir/child", "dir", "child");
    try expectJoined(.posix, "dir/child", "dir/", "child");
    try expectJoined(.posix, "./child", ".", "child");
}

test "a name joined to a root stays below that root" {
    // The root of the current drive.
    try expectJoined(.windows, "\\child", "\\", "child");
    try expectJoined(.windows, "/child", "/", "child");
    // A share, with and without the separator after it.
    try expectJoined(.windows, "\\\\server\\share\\child", "\\\\server\\share", "child");
    try expectJoined(.windows, "\\\\server\\share\\child", "\\\\server\\share\\", "child");
    try expectJoined(.windows, "//server/share\\child", "//server/share", "child");
    // A path that is not read as a drive at all.
    try expectJoined(.windows, "\\\\?\\C:\\dir\\child", "\\\\?\\C:\\dir", "child");
    try expectJoined(.posix, "/child", "/", "child");
}

test "what is a drive or a separator on one system is a name on another" {
    try expectJoined(.posix, "C:/child", "C:", "child");
    try expectJoined(.posix, "dir\\/child", "dir\\", "child");
}

test "a name joined to no path at all is that name" {
    try expectJoined(.windows, "child", "", "child");
    try expectJoined(.posix, "child", "", "child");
}

test "a joined path that does not fit is refused, the separator counted" {
    var path: zrx.Line(8) = try .from("dir");
    try fs.joinAs(.posix, 8, &path, 3, "abcd");
    try std.testing.expectEqualStrings("dir/abcd", path.text());
    try std.testing.expectError(error.PathTooLong, fs.joinAs(.posix, 8, &path, 3, "abcde"));
    // Without a separator to write there is room for one byte more.
    var drive: zrx.Line(8) = try .from("C:");
    try fs.joinAs(.windows, 8, &drive, 2, "abcdef");
    try std.testing.expectEqualStrings("C:abcdef", drive.text());
    try std.testing.expectError(error.PathTooLong, fs.joinAs(.windows, 8, &drive, 2, "abcdefg"));
    var full: zrx.Line(3) = try .from("dir");
    try std.testing.expectError(error.PathTooLong, fs.joinAs(.posix, 3, &full, 3, ""));
}

/// The units of UTF-16 that Windows converts a path into without checking.
const wide_room = std.os.windows.PATH_MAX_WIDE;

/// `count` times `piece`, in `buffer`.
fn repeated(buffer: []u8, piece: []const u8, count: usize) []u8 {
    for (0..count) |i| @memcpy(buffer[i * piece.len ..][0..piece.len], piece);
    return buffer[0 .. count * piece.len];
}

/// Joins `name` to the drive-relative directory `C:` by Windows rules.
fn joinedToDrive(name: []const u8) !zrx.Line(4 * wide_room) {
    var path: zrx.Line(4 * wide_room) = try .from("C:");
    try fs.joinAs(.windows, 4 * wide_room, &path, 2, name);
    return path;
}

test "by Windows rules a path of more UTF-16 units than std converts is refused, however few bytes over it is" {
    // `std` converts a path to UTF-16 in a buffer of `PATH_MAX_WIDE` units
    // and does not check first: a longer one would overrun it on open.
    var buffer: [4 * wide_room]u8 = undefined;
    // After "C:", a name of one byte for each unit that is left, and one more.
    try std.testing.expectEqual(wide_room, (try joinedToDrive(repeated(&buffer, "a", wide_room - 2))).len);
    try std.testing.expectError(error.NameTooLong, joinedToDrive(repeated(&buffer, "a", wide_room - 1)));
    // "é" is two bytes and one unit: twice the bytes, and it is the units
    // that are counted.
    try std.testing.expect((try joinedToDrive(repeated(&buffer, "é", wide_room - 2))).len > wide_room);
    try std.testing.expectError(error.NameTooLong, joinedToDrive(repeated(&buffer, "é", wide_room - 1)));
    // "\u{10000}" is four bytes and two units.
    _ = try joinedToDrive(repeated(&buffer, "\u{10000}", (wide_room - 3) / 2));
    try std.testing.expectError(error.NameTooLong, joinedToDrive(repeated(&buffer, "\u{10000}", (wide_room - 1) / 2)));
}

test "by Windows rules a path cut inside a character is counted, not read past its end" {
    // The directory a source is given is the caller's, and need not be text
    // at all. `std` would refuse it on open; it must not be read past first.
    var buffer: [4 * wide_room]u8 = undefined;
    // "é" until one unit is left, then the first byte of a three-byte
    // character and nothing after it.
    const cut = repeated(&buffer, "é", wide_room - 3);
    buffer[cut.len] = 0xe2;
    _ = try joinedToDrive(buffer[0 .. cut.len + 1]);
    const over = repeated(&buffer, "é", wide_room - 2);
    buffer[over.len] = 0xe2;
    try std.testing.expectError(error.NameTooLong, joinedToDrive(buffer[0 .. over.len + 1]));
}

// ---------------------------------------------------------------------------
// the guide
// ---------------------------------------------------------------------------

const Listing = struct { writer: *Io.Writer };

test "the guide's example lists the files under a directory" {
    var tree: Tree = .init();
    defer tree.deinit();
    try plant(&tree);

    const files = program(fs.walk(tree.path(), max_path, max_depth), .{
        filter(isFile),
        map(field(.path)),
        zrx.write(Listing, "{f}\n"),
    });
    var buffer: [1024]u8 = undefined;
    var writer: Io.Writer = .fixed(&buffer);
    try support.run(files, .{ io, Listing{ .writer = &writer } });

    var lines: usize = 0;
    var written = std.mem.tokenizeScalar(u8, writer.buffered(), '\n');
    while (written.next()) |line| : (lines += 1) {
        try std.testing.expectStringStartsWith(line, tree.path());
        var known = false;
        for (nested) |entry| {
            if (entry[1] == .file and std.mem.eql(u8, line[Tree.path_len + sep.len ..], entry[0])) known = true;
        }
        try std.testing.expect(known);
    }
    try std.testing.expectEqual(5, lines);
}

test "using opens a different reader per path and reads each file before release" {
    const File = struct {
        const Reader = *Io.Reader;
        const Binding = @TypeOf(fs.fileReader(Reader, "", 256));

        fn input(path: []const u8) struct { Binding } {
            return .{fs.fileReader(Reader, path, 256)};
        }

        fn firstByte(reader: Reader, _: []const u8) !u8 {
            return reader.takeByte();
        }
    };

    var tree = Tree.init();
    defer tree.deinit();
    try tree.tmp.dir.writeFile(io, .{ .sub_path = "a", .data = "apple" });
    try tree.tmp.dir.writeFile(io, .{ .sub_path = "b", .data = "berry" });
    const a = tree.with(sep ++ "a");
    const b = tree.with(sep ++ "b");
    const paths = [_][]const u8{ &a, &b, &a };
    var seen: support.Recorder(u8) = .{};
    const work = program(fromSlice(&paths), .{
        zrx.using(File.input, .{map(File.firstByte)}),
        forEach(support.record(u8)),
    });
    try support.run(work, .{ io, &seen });
    try seen.expect("aba");
}
