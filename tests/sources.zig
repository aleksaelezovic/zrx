const std = @import("std");
const z = @import("zrx_test").zrx;
const equal = std.testing.expectEqual;
const strings = std.testing.expectEqualStrings;
const ReadError = error{ ReadFailed, StreamTooLong };
const Log = struct {};
const Input = z.Reader(Log);

test "run accepts a runtime source and a fresh cursor each time" {
    const H = struct {
        var total: u32 = 0;
        fn add(n: u8) void {
            total += n;
        }
        fn run(bytes: []const u8) !void {
            try z.run(z.pipe(.{ z.take(2), z.forEach(add) }), z.fromSlice(bytes));
        }
    };
    var data = [_]u8{ 1, 2, 3 };
    try H.run(&data);
    data[0] = 4;
    try H.run(&data);
    try equal(9, H.total);
}

test "concat supports runtime selection and a push-only receiver" {
    const Out = struct {
        const first = z.concat(.{ z.range(u8, 'a', 'c'), z.fromSlice("cd") });
        const second = z.concat(.{ z.range(u8, 'w', 'x'), z.fromSlice("xyz") });
        bytes: [3]u8 = undefined,
        len: usize = 0,

        pub fn push(self: *@This(), byte: u8) z.Flow {
            self.bytes[self.len] = byte;
            self.len += 1;
            return if (self.len == self.bytes.len) .done else .more;
        }
        fn check(which: bool, expected: []const u8) !void {
            const input = if (which) first else second;
            var out: @This() = .{};
            input.run(&out);
            try strings(expected, out.bytes[0..out.len]);
        }
    };
    try Out.check(true, "abc");
    try Out.check(false, "wxy");
}

test "concat accepts a large comptime tuple" {
    comptime {
        const item = z.fromSlice("x");
        const fields: [512]type = @splat(@TypeOf(item));
        var inputs: @Tuple(&fields) = undefined;
        for (0..fields.len) |i| inputs[i] = item;
        _ = z.concat(inputs);
    }
}

test "nested concat reads current values from the same scope" {
    const Count = struct { value: u8 };
    const Increment = struct {
        pub const Item = u8;
        pub fn run(_: @This(), ctx: anytype) void {
            ctx.get(*Count).value += 1;
        }
    };
    const Read = struct {
        pub const Item = u8;
        pub fn run(_: @This(), ctx: anytype) void {
            _ = ctx.push(ctx.get(Count).value);
        }
        var seen: u32 = 0;
        fn record(value: u8) void {
            seen = seen * 10 + value;
        }
    };
    const app = z.provide(.{z.value(Count{ .value = 1 })}, z.forEach(Read.record));
    try z.run(app, z.concat(.{ Read{}, z.concat(.{ Increment{}, Read{}, Increment{} }), Read{} }));
    try equal(123, Read.seen);
}

test "concat preserves order and flushes once across nested runtime sources" {
    const H = struct {
        var result: u32 = 0;
        var flushes: usize = 0;
        fn append(n: u32, digit: u8) u32 {
            return n * 10 + digit;
        }
        fn save(n: u32) void {
            result = n;
            flushes += 1;
        }
        fn run(first: u8, tail: []const u8) !void {
            const input = z.concat(.{
                z.fromValue(first),
                z.range(u8, first + 1, 4),
                z.range(u8, 9, 0),
                z.concat(.{z.fromSlice(tail)}),
            });
            try z.run(z.pipe(.{ z.fold(0, append), z.forEach(save) }), input);
        }
    };
    try H.run(1, &.{ 4, 5 });
    try equal(12345, H.result);
    try equal(1, H.flushes);
    try H.run(3, &.{});
    try equal(3, H.result);
    try equal(2, H.flushes);
}

test "range handles integer types that cannot represent a positive step" {
    const H = struct {
        var count: usize = 0;
        fn save(item: anytype) void {
            if (@TypeOf(item) != i1 or item != -1) @panic("unexpected range item");
            count += 1;
        }
    };
    try z.run(z.forEach(H.save), z.range(u0, 0, 0));
    try z.run(z.forEach(H.save), z.range(i1, -1, 0));
    try equal(1, H.count);
}

test "done on the final item skips later sources at every nesting level" {
    const Never = struct {
        pub const Item = i8;
        pub fn run(_: @This(), _: anytype) void {
            @panic("started a source after done");
        }
        var sum: i16 = 0;
        fn save(n: i8) void {
            sum += n;
        }
    };
    const input = comptime z.concat(.{
        z.fromValue(@as(i8, -2)),
        z.concat(.{ z.range(i8, -1, 1), Never{} }),
        Never{},
    });
    try z.run(z.pipe(.{ z.take(3), z.forEach(Never.save) }), input);
    try equal(-3, Never.sum);
}

test "fromIterator borrows its cursor and never pulls ahead of done" {
    const H = struct {
        var seen: [3]u8 = undefined;
        var count: usize = 0;
        fn save(word: []const u8) void {
            seen[count] = word[0];
            count += 1;
        }
    };
    var words = std.mem.tokenizeScalar(u8, "a bb ccc", ' ');
    const source = z.fromIterator(&words);
    try z.run(z.pipe(.{ z.take(1), z.forEach(H.save) }), source);
    try equal(1, H.count);
    try z.run(z.forEach(H.save), source);
    try equal(3, H.count);
    try strings("abc", &H.seen);
}

test "source and iterator methods can accept less aligned pointers" {
    const Source = struct {
        pub const Item = u32;
        remaining: u32 = 2,

        pub fn run(self: *align(1) @This(), ctx: anytype) void {
            z.fromIterator(self).run(ctx);
        }
        pub fn next(self: *align(1) @This()) ?u32 {
            if (self.remaining == 0) return null;
            self.remaining -= 1;
            return self.remaining;
        }
        var count: usize = 0;
        fn save(_: u32) void {
            count += 1;
        }
    };
    try z.run(z.forEach(Source.save), Source{});
    try equal(2, Source.count);
}

test "direct runs push the declared error union to a generic context" {
    const Cursor = struct {
        first: bool = true,
        pub fn next(self: *@This()) error{Broken}!?u8 {
            if (!self.first) return error.Broken;
            self.first = false;
            return 'a';
        }
    };
    var cursor = Cursor{};
    inline for (.{ z.fromIterator(&cursor), z.lines(Input, 1), z.lineViews(Input) }) |source| {
        const Ctx = struct {
            reader: std.Io.Reader = .fixed("a\nb"),
            count: usize = 0,

            pub fn get(self: *@This(), T: type) T {
                return .{ .inner = &self.reader };
            }
            pub fn push(self: *@This(), item: anytype) z.Flow {
                if (@TypeOf(item) != @TypeOf(source).Item) @compileError("wrong source item type");
                self.count += 1;
                return .more;
            }
        };
        var ctx: Ctx = .{};
        source.run(&ctx);
        try equal(2, ctx.count);
    }
}

test "a failed iterator pushes one error item and concat continues" {
    const Cursor = struct {
        index: usize = 0,
        pub fn next(self: *@This()) error{Broken}!?u8 {
            defer self.index += 1;
            return switch (self.index) {
                0 => 'a',
                1 => error.Broken,
                else => @panic("pulled after error"),
            };
        }
        var seen: [3]u8 = undefined;
        var count: usize = 0;
        fn save(item: error{Broken}!u8) void {
            seen[count] = item catch '!';
            count += 1;
        }
    };
    var cursor = Cursor{};
    const tail: error{Broken}!u8 = 'b';
    try z.run(z.forEach(Cursor.save), z.concat(.{ z.fromIterator(&cursor), z.fromValue(tail) }));
    try equal(2, cursor.index);
    try equal(3, Cursor.count);
    try strings("a!b", &Cursor.seen);
}

test "concat reads from different readers in a single acquired scope" {
    const Other = struct {};
    const H = struct {
        var opens: usize = 0;
        var closes: usize = 0;
        var cursor: std.Io.Reader = .fixed("b\n");
        fn open() z.Reader(Other) {
            opens += 1;
            return .{ .inner = &cursor };
        }
        fn close(_: z.Reader(Other)) void {
            closes += 1;
        }
        var seen: [2]u8 = undefined;
        var count: usize = 0;
        fn save(item: ReadError!z.Line(1)) void {
            if (opens != 1 or closes != 0) @panic("wrong resource lifetime");
            seen[count] = (item catch unreachable).text()[0];
            count += 1;
        }
    };
    const app = z.provide(.{
        z.value(Memory{ .bytes = "a" }), z.reader(Memory, 0), z.resource(H.open, H.close),
    }, z.forEach(H.save));
    try z.run(app, z.concat(.{ z.lines(Input, 1), z.lines(z.Reader(Other), 1) }));
    try equal(1, H.closes);
    try equal(2, H.count);
    try strings("ab", &H.seen);
}

// A custom input can supply the bare interface without using the buffer.
const Memory = struct {
    pub const Key = Log;
    bytes: []const u8,

    pub fn reader(self: *Memory, _: []u8) std.Io.Reader {
        return .fixed(self.bytes);
    }
};

// This input needs both a stable concrete reader and a stable byte buffer.
const ShortReads = struct {
    pub const Key = Log;
    calls: []const std.testing.Reader.Call,

    pub fn reader(self: *ShortReads, buffer: anytype) std.testing.Reader {
        if (@TypeOf(buffer) != []u8) @compileError("reader must receive a byte slice");
        return .init(buffer, self.calls);
    }
};

test "owned lines survive refills and teardown, including empty and unterminated lines" {
    const H = struct {
        var saved: [4]z.Line(5) = undefined;
        var count: usize = 0;
        fn save(item: ReadError!z.Line(5)) void {
            saved[count] = item catch unreachable;
            count += 1;
        }
    };
    const input = ShortReads{ .calls = &.{ .{ .buffer = "abc" }, .{ .buffer = "de\n\nX\r\nlast!" } } };
    inline for (.{ 0, 1, 2, 5, 6, 16 }) |size| {
        const app = z.provide(.{ .{z.reader(ShortReads, size)}, z.value(input) }, z.forEach(H.save));
        H.count = 0;
        try z.run(app, z.lines(Input, 5));
        try equal(4, H.count);
        try strings("abcde", H.saved[0].text());
        try strings("", H.saved[1].text());
        try strings("X\r", H.saved[2].text());
        try strings("last!", H.saved[3].text());
    }
}

test "Line.from copies bytes and checks capacity" {
    var bytes = [_]u8{ 0, 0xff };
    const line = try z.Line(2).from(&bytes);
    bytes[1] = 0;
    try strings("\x00\xff", line.text());
    try std.testing.expectError(error.StreamTooLong, z.Line(1).from(&bytes));
}

test "views borrow the reader bytes and leave no extra line after a trailing LF" {
    const H = struct {
        const bytes = "one\n\ntwo\r\n";
        var count: usize = 0;
        fn save(item: ReadError![]const u8) void {
            const view = item catch unreachable;
            const expected = [_][]const u8{ "one", "", "two\r" };
            const offsets = [_]usize{ 0, 4, 5 };
            if (view.ptr != bytes.ptr + offsets[count]) @panic("view was copied");
            strings(expected[count], view) catch unreachable;
            count += 1;
        }
    };
    const deps = .{ z.value(Memory{ .bytes = H.bytes }), z.reader(Memory, 0) };
    try z.run(z.provide(deps, z.forEach(H.save)), z.lineViews(Input));
    try equal(3, H.count);
}

test "lineViews stops when a full indirect reader cannot make progress" {
    const Ctx = struct {
        reader: *std.Io.Reader,
        count: usize = 0,

        pub fn get(self: *@This(), T: type) T {
            return .{ .inner = self.reader };
        }
        pub fn push(self: *@This(), item: ReadError![]const u8) z.Flow {
            std.testing.expectError(error.StreamTooLong, item) catch unreachable;
            self.count += 1;
            return .more;
        }
    };
    var input: std.Io.Reader = .fixed("abcd\n");
    var buffer: [3]u8 = undefined;
    var reader = std.testing.ReaderIndirect.init(&input, &buffer);
    var ctx = Ctx{ .reader = &reader.interface };
    z.lineViews(Input).run(&ctx);
    try equal(1, ctx.count);
    try strings("abc", reader.interface.buffered());
    try strings("d\n", input.buffered());
}

test "empty input, empty lines, and EOF without LF" {
    const H = struct {
        var count: usize = 0;
        fn empty(item: ReadError!z.Line(0)) void {
            if ((item catch unreachable).len != 0) unreachable;
            count += 1;
        }
        fn view(item: ReadError![]const u8) void {
            strings("end", item catch unreachable) catch unreachable;
            count += 1;
        }
        fn deps(comptime bytes: []const u8) @TypeOf(.{ z.value(Memory{ .bytes = bytes }), z.reader(Memory, 0) }) {
            return .{ z.value(Memory{ .bytes = bytes }), z.reader(Memory, 0) };
        }
    };
    try z.run(z.provide(H.deps(""), z.forEach(H.empty)), z.lines(Input, 0));
    try z.run(z.provide(H.deps(""), z.forEach(H.view)), z.lineViews(Input));
    try equal(0, H.count);
    try z.run(z.provide(H.deps("\n\n"), z.forEach(H.empty)), z.lines(Input, 0));
    try equal(2, H.count);
    try z.run(z.provide(H.deps("end"), z.forEach(H.view)), z.lineViews(Input));
    try equal(3, H.count);
}

test "same-size aliases have independent buffers, cursors and stable output types" {
    const Other = struct {};
    const H = struct {
        var count: usize = 0;
        fn consume(first: Input, second: z.Reader(Other), item: ReadError![]const u8) void {
            if (first.inner == second.inner or first.inner.buffer.ptr == second.inner.buffer.ptr)
                @panic("shared reader state");
            const expected = [_][]const u8{ "a", "bb" };
            strings(expected[count], item catch unreachable) catch unreachable;
            if (count == 1) strings("a", (second.inner.takeDelimiter('\n') catch unreachable).?) catch unreachable;
            count += 1;
        }
    };
    const binding = z.reader(ShortReads, 4);
    const app = z.provide(.{
        binding, binding.as(Other), z.value(ShortReads{ .calls = &.{.{ .buffer = "a\nbb\n" }} }),
    }, z.forEach(H.consume));
    try z.run(app, z.lineViews(Input));
    try equal(2, H.count);
}

test "a handler can borrow a reader in a fresh using scope on every push" {
    const H = struct {
        var seen: [2]u8 = undefined;
        var count: usize = 0;
        fn read(input: Input, _: u8) u8 {
            return input.inner.takeByte() catch unreachable;
        }
        fn save(item: u8) void {
            seen[count] = item;
            count += 1;
        }
    };
    const deps = .{ z.reader(Memory, 0), z.value(Memory{ .bytes = "xy" }) };
    const app = z.provide(deps, .{ z.using(.{deps}, z.map(H.read)), z.forEach(H.save) });
    try z.run(app, z.fromSlice("ab"));
    try equal(2, H.count);
    try strings("xx", &H.seen);
}

test "done leaves the next line for another run on the same reader" {
    const H = struct {
        var cursor: std.Io.Reader = .fixed("one\ntwo\nthree\n");
        var total: usize = 0;
        fn length(line: ReadError!z.Line(3)) usize {
            return (line catch unreachable).len;
        }
        fn view(bytes: ReadError![]const u8) usize {
            return (bytes catch unreachable).len;
        }
        fn sum(n: usize) void {
            total += n;
        }
    };
    const deps = .{z.value(Input{ .inner = &H.cursor })};
    const tail = .{ z.take(1), z.forEach(H.sum) };
    try z.run(z.provide(deps, .{ z.map(H.length), tail }), z.lines(Input, 3));
    try strings("two\nthree\n", H.cursor.buffered());
    try z.run(z.provide(deps, .{ z.map(H.view), tail }), z.lineViews(Input));
    try strings("three\n", H.cursor.buffered());
    try equal(6, H.total);
}

test "oversize and read failure each push one final error and flush normally" {
    const H = struct {
        var delivered: usize = 0;
        var failed: ?ReadError = null;
        var flushed: usize = 0;

        pub fn push(_: anytype, item: anytype) z.Flow {
            if (failed != null) @panic("push after terminal error");
            const line = item catch |err| {
                failed = err;
                return .more;
            };
            const bytes = if (@TypeOf(line) == []const u8) line else line.text();
            strings("ok", bytes) catch unreachable;
            delivered += 1;
            return .more;
        }
        pub fn flush(_: anytype) void {
            flushed += 1;
        }

        fn check(err: ReadError) !void {
            try equal(1, delivered);
            try equal(err, failed.?);
            try equal(1, flushed);
            delivered = 0;
            failed = null;
            flushed = 0;
        }
    };
    const input = ShortReads{ .calls = &.{.{ .buffer = "ok\nlong\nskip\n" }} };
    const small = z.provide(.{ z.value(input), z.reader(ShortReads, 3) }, z.Stream(H));
    const Broken = struct {
        pub const Key = Log;
        pub fn reader(_: *@This(), buffer: []u8) std.Io.Reader {
            var r: std.Io.Reader = .failing;
            r.buffer = buffer;
            @memcpy(buffer[0..4], "ok\nx");
            r.end = 4;
            return r;
        }
    };
    const broken = z.provide(.{ z.value(Broken{}), z.reader(Broken, 8) }, z.Stream(H));
    inline for (.{ z.lines(Input, 2), z.lineViews(Input) }) |source| {
        try z.run(small, source);
        try H.check(error.StreamTooLong);
        try z.run(broken, source);
        try H.check(error.ReadFailed);
    }
}

test "a file closes after flush or during rollback, never after a failed open" {
    const Io = std.Io;
    const H = struct {
        var events: [8]u8 = undefined;
        var n: usize = 0;
        fn event(c: u8) void {
            events[n] = c;
            n += 1;
        }
        fn open(_: ?*anyopaque, _: Io.Dir, path: []const u8, _: Io.Dir.OpenFileOptions) Io.File.OpenError!Io.File {
            event('o');
            if (std.mem.eql(u8, path, "missing")) return error.FileNotFound;
            return .stdin();
        }
        fn close(_: ?*anyopaque, files: []const Io.File) void {
            if (files.len != 1) unreachable;
            event('c');
        }
        const table = blk: {
            var v = Io.failing.vtable.*;
            v.dirOpenFile = open;
            v.fileClose = close;
            break :blk v;
        };
        const io: Io = .{ .userdata = null, .vtable = &table };

        pub fn push(_: anytype, _: u8) z.Flow {
            event('p');
            return .more;
        }
        pub fn flush(_: anytype) void {
            event('f');
        }
    };
    const Other = struct {};
    const deps = .{ z.value(H.io), z.file(Log, "log"), z.reader(z.File(Log), 8) };
    const missing = z.file(Other, "missing");
    const sink = z.Stream(H);
    const data = z.fromSlice("x");
    try z.run(z.provide(deps, sink), data);
    try strings("opfc", H.events[0..H.n]);
    H.n = 0;
    try std.testing.expectError(error.FileNotFound, z.run(z.provide(.{ deps, missing }, sink), data));
    try strings("ooc", H.events[0..H.n]);
    H.n = 0;
    try z.run(z.provide(.{ z.value(H.io), z.stdin(Log) }, sink), data);
    try strings("pf", H.events[0..H.n]);
}
