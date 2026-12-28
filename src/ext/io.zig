//! Files supply readers. Line sources and handlers share a reader by key.
const std = @import("std");
const Io = std.Io;
const di = @import("../core/di.zig");
const types = @import("../core/types.zig");

/// A file binding owns the handle it opens. The stdin binding borrows it.
pub fn File(K: type) type {
    return struct {
        pub const Key = K;
        file: Io.File,
        io: Io,
        streaming: bool = false,

        pub fn reader(self: *const @This(), buffer: []u8) Io.File.Reader {
            if (self.streaming) return self.file.readerStreaming(self.io, buffer);
            return self.file.reader(self.io, buffer);
        }

        fn standardInput(io: Io) @This() {
            return .{ .file = Io.File.stdin(), .io = io, .streaming = true };
        }

        fn close(self: @This()) void {
            self.file.close(self.io);
        }
    };
}

/// Open a file at scope acquisition. Pass a path or a function taking
/// std.process.Init and returning a path (optionally an error union).
pub fn file(Key: type, comptime path: anytype) FileBinding(Key, path) {
    return .{};
}

fn FileBinding(Key: type, comptime path: anytype) type {
    const F = File(Key);
    const Open = struct {
        fn open(io: Io, name: []const u8) !F {
            return .{ .file = try Io.Dir.cwd().openFile(io, name, .{}), .io = io };
        }

        fn literal(io: Io) !F {
            return open(io, path);
        }

        fn resolved(io: Io, context: std.process.Init) !F {
            const name = path(context);
            return open(io, if (@typeInfo(@TypeOf(name)) == .error_union) try name else name);
        }
    };
    const acquire = if (@typeInfo(@TypeOf(path)) == .@"fn") Open.resolved else Open.literal;
    return @TypeOf(di.resource(acquire, F.close));
}

/// Borrow standard input in streaming mode, including when redirected.
/// A buffered reader can read past the line that caused .done. Ending its
/// scope discards those unread bytes. To resume across runs, keep one reader
/// alive in the caller and supply the same Reader(Key) with z.value each time.
pub fn stdin(Key: type) @TypeOf(di.resource(File(Key).standardInput, noop)) {
    return .{};
}

fn noop(_: anytype) void {}

/// All consumers of the same binding share one cursor and its buffered bytes.
pub fn Reader(K: type) type {
    return struct {
        pub const Key = K;
        inner: *Io.Reader,
    };
}

/// Input declares Key and reader(self, buffer: []u8). Return Io.Reader or
/// a movable value with an interface: Io.Reader field. Input owns cleanup.
/// .as(OtherKey) gives a reader its own buffer and state. Streaming readers
/// on the same handle still share the underlying stream position.
pub fn reader(Input: type, comptime size: usize) ReaderBinding(Input, size, Input.Key) {
    return .{};
}

fn ReaderBinding(Input: type, comptime size: usize, Key: type) type {
    const State = @TypeOf(types.sample(*Input).reader(types.sample([]u8)));
    if (State != Io.Reader and (@typeInfo(State) != .@"struct" or
        !@hasField(State, "interface") or @FieldType(State, "interface") != Io.Reader))
        @compileError("reader must return std.Io.Reader or a struct with an interface: std.Io.Reader field");

    // The input, capacity and output key all contribute to this private type.
    const BufferedReader = struct {
        buffer: [size]u8 = undefined,
        state: State = undefined,

        // Both the bytes and the concrete reader need their final addresses
        // before we give the interface pointer to the source or a handler.
        fn bind(input: *Input, buffered: *@This()) Reader(Key) {
            const buffer: []u8 = &buffered.buffer;
            buffered.state = input.reader(buffer);
            return .{ .inner = if (State == Io.Reader) &buffered.state else &buffered.state.interface };
        }
    };

    return struct {
        // Report duplicates by public key. DI acquires the buffer before bind.
        pub const zrx_bindings: types.BindingGroup = .{ .members = @TypeOf(.{
            di.resource(BufferedReader.bind, noop),
            di.value(BufferedReader{}),
        }) };

        pub fn as(_: @This(), OtherKey: type) ReaderBinding(Input, size, OtherKey) {
            return .{};
        }
    };
}

/// A line owns its bytes. text() borrows them from this particular value.
pub fn Line(comptime max: usize) type {
    return struct {
        bytes: [max]u8,
        len: usize,

        pub fn from(bytes: []const u8) error{StreamTooLong}!@This() {
            if (bytes.len > max) return error.StreamTooLong;
            var line: @This() = .{ .bytes = undefined, .len = bytes.len };
            @memcpy(line.bytes[0..bytes.len], bytes);
            return line;
        }

        pub fn text(self: *const @This()) []const u8 {
            return self.bytes[0..self.len];
        }
    };
}

/// Emit error{ ReadFailed, StreamTooLong }!Line(max) without LF, including
/// empty lines and a final unterminated line. A CR before LF is preserved.
/// The limit excludes LF and can exceed the reader buffer. A failed line
/// may have consumed a prefix. Push the error once and end the source.
pub fn lines(Input: type, comptime max: usize) Lines(Input, max) {
    return .{};
}

/// Emit error{ ReadFailed, StreamTooLong }![]const u8 with the same LF rules.
/// For files and stdin, allow N + 1 buffer bytes for N bytes of text. The
/// extra byte lets the reader detect LF or EOF. A final line that fills the
/// buffer exactly can produce StreamTooLong even without LF.
/// Borrow each line for one push. Reading again from the same reader
/// invalidates the view, including a read from a handler sharing this cursor.
/// Use lines() or copy the bytes before retaining them in a batch or fold.
/// The first error ends the source.
pub fn lineViews(Input: type) Lines(Input, null) {
    return .{};
}

const ReadError = error{ ReadFailed, StreamTooLong };

fn Lines(Input: type, comptime max: ?usize) type {
    return struct {
        pub const Item = ReadError!(if (max) |n| Line(n) else []const u8);

        pub fn run(_: @This(), ctx: anytype) void {
            const input = ctx.get(Input);
            const result = if (max) |n| pushLines(n, input.inner, ctx) else pushViews(input.inner, ctx);
            result catch |err| {
                _ = ctx.push(@as(Item, err));
            };
        }
    };
}

fn pushLines(comptime max: usize, input: *Io.Reader, ctx: anytype) ReadError!void {
    // streamDelimiterEnding needs one byte of lookahead on unbuffered inputs.
    var byte: [1]u8 = undefined;
    var fallback = input.limited(.unlimited, &byte);
    const r = if (input.buffer.len == 0) &fallback.interface else input;
    while (true) {
        var line: Line(max) = undefined;
        var out: Io.Writer = .fixed(&line.bytes);
        line.len = r.streamDelimiterEnding(&out, '\n') catch |err| switch (err) {
            error.WriteFailed => return error.StreamTooLong,
            error.ReadFailed => return error.ReadFailed,
        };
        if (r.bufferedLen() == 0) {
            if (line.len != 0) _ = ctx.push(@as(ReadError!Line(max), line));
            return;
        }
        r.toss(1);
        if (ctx.push(@as(ReadError!Line(max), line)) == .done) return;
    }
}

fn pushViews(r: *Io.Reader, ctx: anytype) ReadError!void {
    const Item = ReadError![]const u8;
    while (try findLineFeed(r)) |lf| {
        const line = r.buffered()[0..lf];
        r.toss(lf + 1);
        if (ctx.push(@as(Item, line)) == .done) return;
    }

    const tail = r.buffered();
    if (tail.len == 0) return;
    r.tossBuffered();
    _ = ctx.push(@as(Item, tail));
}

// Return the offset of LF, or null at EOF. Leave the bytes in the reader.
// Zig 0.17.0's takeDelimiter can loop forever on a full indirect reader.
// See https://codeberg.org/ziglang/zig/issues/36689
fn findLineFeed(r: *Io.Reader) ReadError!?usize {
    var scanned: usize = 0;
    while (true) {
        const bytes = r.buffered();
        if (std.mem.findScalarPos(u8, bytes, scanned, '\n')) |lf| return lf;
        if (bytes.len == r.buffer.len) break;

        scanned = bytes.len;
        r.fillMore() catch |err| switch (err) {
            error.EndOfStream => return null,
            error.ReadFailed => return error.ReadFailed,
        };
    }

    // A full buffer can still be the final line. Probe for EOF once without
    // consuming another byte.
    var probe: Io.Writer = .failing;
    _ = r.vtable.stream(r, &probe, .limited(1)) catch |err| switch (err) {
        error.EndOfStream => return null,
        error.ReadFailed => return error.ReadFailed,
        error.WriteFailed => return error.StreamTooLong,
    };
    return error.StreamTooLong;
}
