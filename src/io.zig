//! Text in and out of a pipe, on top of `std.Io.Reader` and `std.Io.Writer`.
//!
//! Writers and readers are ordinary dependencies. A *role* is the type they
//! are keyed by: `*std.Io.Writer` itself, or a struct with a single
//! `writer: *std.Io.Writer` field (`reader: *std.Io.Reader` for input) when a
//! program has more than one. Print flushes the writer it uses.
//!
//! Nothing here opens anything: where a reader or a writer comes from is a
//! binding. The standard streams are `zrx.ext.process`'s and files are
//! `zrx.ext.fs`'s.
const std = @import("std");
const Io = std.Io;
const di = @import("di.zig");
const core = @import("pipe.zig");
const Flow = core.Flow;
const End = core.End;

pub const ReaderRole = StreamRole("reader", Io.Reader);
pub const WriterRole = StreamRole("writer", Io.Writer);

/// An existing role can carry other data. A binding that constructs a
/// role only knows how to supply the stream field.
fn StreamRole(comptime name: []const u8, comptime Interface: type) type {
    return struct {
        pub const field = name;
        pub const pointer = "*std." ++ @typeName(Interface);
        pub const member = field ++ ": " ++ pointer;

        fn accepts(comptime Role: type) bool {
            return Role == *Interface or (@typeInfo(Role) == .@"struct" and
                @hasField(Role, field) and @FieldType(Role, field) == *Interface);
        }

        pub fn canMake(comptime Role: type) bool {
            return Role == *Interface or (accepts(Role) and @typeInfo(Role).@"struct".field_names.len == 1);
        }

        pub fn expect(comptime who: []const u8, comptime Role: type) void {
            if (!accepts(Role)) @compileError(who ++ ": `" ++ @typeName(Role) ++ "` is not a " ++ field ++
                " role; use `" ++ pointer ++ "` or a struct with a `" ++ member ++ "` field");
        }

        pub fn expectProvidedRole(comptime who: []const u8, comptime Role: type) void {
            expect(who, Role);
            if (!canMake(Role)) @compileError(who ++ ": it makes the `" ++ @typeName(Role) ++
                "` it provides, so that must be `" ++ pointer ++ "` or a role with a single `" ++ member ++ "` field");
        }

        pub fn get(role: anytype) *Interface {
            return if (@TypeOf(role) == *Interface) role else @field(role, field);
        }

        pub fn make(comptime Role: type, stream: *Interface) Role {
            if (Role == *Interface) return stream;
            var role: Role = undefined;
            @field(role, field) = stream;
            return role;
        }
    };
}

pub fn expectProvided(comptime who: []const u8, comptime Env: type, comptime T: type) void {
    if (!di.has(Env, T)) @compileError(
        who ++ ": needs dependency `" ++ @typeName(T) ++ "`, which is not provided here; provided: " ++ di.listTypes(di.types(Env)),
    );
}

// ---------------------------------------------------------------------------
// Output
// ---------------------------------------------------------------------------

/// Ends the pipe by formatting every item to the writer keyed by `Role`:
/// `print(Stdout, "{d}\n")`. A tuple item supplies several format arguments.
/// Each item is flushed as it is printed; `write` flushes once, at the end.
pub fn print(comptime Role: type, comptime format: []const u8) Text("print", Role, format, .every_item) {
    return .{};
}

/// `print`, flushed only at the end of the stream: items stay in the
/// writer's buffer until it fills. For output nobody reads as it is produced.
pub fn write(comptime Role: type, comptime format: []const u8) Text("write", Role, format, .at_end) {
    return .{};
}

fn Text(comptime who: []const u8, comptime Role: type, comptime format: []const u8, comptime flush: enum { every_item, at_end }) type {
    WriterRole.expect(who, Role);
    return struct {
        pub const zrx_inspection = @import("inspection/metadata.zig").declare(@This(), .{ .emission = .terminal });
        pub const zrx_meta = .{ .zrx = .{ .format = format } };

        const Op = @This();
        pub const zrx_operator = who;

        pub fn Stage(comptime Env: type, comptime In: type) type {
            expectProvided(who, Env, Role);
            return struct {
                pub const Output = End;

                writer: *Io.Writer,

                pub fn init(self: *@This(), _: *const Op, env: Env) void {
                    self.writer = WriterRole.get(di.get(env, Role));
                }

                pub fn push(self: *@This(), item: In, _: anytype) !Flow {
                    try self.writer.print(format, if (comptime di.isTuple(In)) item else .{item});
                    if (flush == .every_item) try self.writer.flush();
                    return .more;
                }
                pub fn finish(self: *@This(), _: anytype) Io.Writer.Error!void {
                    try self.writer.flush();
                }
            };
        }
    };
}

// ---------------------------------------------------------------------------
// Input
// ---------------------------------------------------------------------------

/// A line with its bytes stored inline, without the newline. Also serves as
/// owned text of bounded length: `Line(32).from(name)`.
pub fn Line(comptime max_line_bytes: usize) type {
    return struct {
        bytes: [max_line_bytes]u8,
        len: usize,

        /// A line holding a copy of `bytes`; `error.StreamTooLong` if there are too many.
        pub fn from(bytes: []const u8) error{StreamTooLong}!@This() {
            if (bytes.len > max_line_bytes) return error.StreamTooLong;
            var line: @This() = .{ .bytes = undefined, .len = bytes.len };
            @memcpy(line.bytes[0..line.len], bytes);
            return line;
        }

        pub fn text(self: *const @This()) []const u8 {
            return self.bytes[0..self.len];
        }

        pub fn format(self: @This(), writer: *Io.Writer) Io.Writer.Error!void {
            try writer.writeAll(self.text());
        }

        /// `std.json` formats a line like a byte slice. By default, valid
        /// UTF-8 becomes a JSON string and invalid UTF-8 becomes an array
        /// of numbers. `emit_strings_as_arrays` uses arrays for both.
        pub fn jsonStringify(self: *const @This(), json: anytype) !void {
            try json.write(self.text());
        }

        /// `std.json` reads a line like a byte slice, and what it read is
        /// copied: a string, or an array of numbers. A text of more bytes
        /// than a line holds is `error.LengthMismatch`, which is `std.json`'s.
        /// Read from text, as by `std.json.parseFromSlice`.
        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            const bytes = try std.json.innerParse([]const u8, allocator, source, options);
            return from(bytes) catch error.LengthMismatch;
        }

        /// The same, read from a `std.json.Value`, as by
        /// `std.json.parseFromValue`.
        pub fn jsonParseFromValue(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !@This() {
            const bytes = try std.json.innerParseFromValue([]const u8, allocator, source, options);
            return from(bytes) catch error.LengthMismatch;
        }
    };
}

/// The lines of the reader keyed by `Role`. The reader buffer must have
/// room for `max_line_bytes + 1` bytes to accept a maximum-length line and its newline.
/// On `error.StreamTooLong`, the reader stays at the start of the rejected line.
pub fn lines(comptime Role: type, comptime max_line_bytes: usize) Lines(Role, max_line_bytes) {
    return .{};
}

fn Lines(comptime Role: type, comptime max_line_bytes: usize) type {
    ReaderRole.expect("lines", Role);
    return struct {
        pub const zrx_source = {};
        pub const Item = Line(max_line_bytes);

        pub fn run(_: *const @This(), env: anytype, down: anytype) !void {
            comptime expectProvided("lines", @TypeOf(env), Role);
            return pushLines(max_line_bytes, ReaderRole.get(di.get(env, Role)), down);
        }
    };
}

fn pushLines(comptime max_line_bytes: usize, reader: *Io.Reader, down: anytype) !void {
    while (true) {
        const buffered_line = reader.peekDelimiterInclusive('\n') catch |err| switch (err) {
            error.EndOfStream => reader.buffered(),
            else => |e| return e,
        };
        if (buffered_line.len == 0) return;
        const text = if (buffered_line[buffered_line.len - 1] == '\n')
            buffered_line[0 .. buffered_line.len - 1]
        else
            buffered_line;
        const line: Line(max_line_bytes) = try .from(text);
        reader.toss(buffered_line.len);
        if (try down.push(line) == .done) return;
    }
}
