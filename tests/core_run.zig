const std = @import("std");
const z = @import("zrx");
const app = z.app;
const demo = @import("rows_fixture.zig");
const expect = std.testing.expectEqual;
const expectError = std.testing.expectError;
const string = std.testing.expectEqualStrings;

test "of is reusable, independently specializes a generic pipe and retains metadata" {
    const p = z.pipe(.{z.flatten()}).withMeta(.{ .app = .{ .name = "items" } });
    const Small = p.of([]const u8);
    const Large = p.of([4]u64);
    try expect([]const u8, Small.Input);
    try expect(u8, Small.Output);
    try expect(u64, Large.Output);
    try expect(Small, p.of([]const u8));
    try string("items", Large.zrx_meta.app.name);
}

test "each call gets new stream state and there is no runtime app instance" {
    const TestApp = app(.{ demo.base, z.input(*demo.Report), z.input(std.Io) });
    try expect(0, @sizeOf(TestApp));
    try expect(TestApp.plan.jobs[0].Stream, demo.job.plan.jobs[0].Stream);
    var out: demo.Report = .{};
    try TestApp.run(.{ std.testing.io, &out, demo.Rows{ .items = &.{ 3, 4 } } });
    try expect(7, out.total);
    try TestApp.run(.{ demo.Rows{ .items = &.{} }, std.testing.io, &out });
    try expect(0, out.total);
    try expect(2, out.writes);
    try expect(2, out.flushes);
}

const Trace = struct {
    buf: [40]u8 = undefined,
    n: usize = 0,
    fail: enum { never, acquire, write, flush } = .never,
    fn put(self: *Trace, ch: u8) void {
        self.buf[self.n] = ch;
        self.n += 1;
    }
    fn items(self: *const Trace) []const u8 {
        return self.buf[0..self.n];
    }
};

const Session = struct {
    trace: *Trace,
    fn start(t: *Trace) Session {
        t.put('S');
        return .{ .trace = t };
    }
    fn stop(self: *Session) void {
        self.trace.put('s');
    }
};
const Writer = struct {
    session: *Session,
    fn start(s: *Session) error{Unavailable}!Writer {
        s.trace.put('W');
        if (s.trace.fail == .acquire) return error.Unavailable;
        return .{ .session = s };
    }
    fn stop(self: *Writer) void {
        self.session.trace.put('w');
    }
};
fn SourceSpec(In: type) type {
    if (In != void) @compileError("expected a trigger");
    return struct {
        pub const Output = u32;
        t: *Trace,
        pub fn push(self: *@This(), _: void, dest: anytype) z.Flow {
            self.t.put('>');
            for ([_]u32{ 1, 2, 3 }) |item| {
                self.t.put('i');
                if (dest.push(item) == .done) return .done;
            }
            return .more;
        }
    };
}
const Errors = error{ WriteFailed, FlushFailed };
const Status = Errors!void;
const write = z.stream(struct {
    pub const Output = Status;
    writer: *Writer,
    stopped: bool = false,

    pub fn push(self: *@This(), _: u32, dest: anytype) z.Flow {
        if (self.stopped) return .done;
        const t = self.writer.session.trace;
        t.put('o');
        const status: Status = if (t.fail == .write) error.WriteFailed else {};
        const flow = dest.push(status);
        self.stopped = flow == .done;
        return flow;
    }

    pub fn flush(self: *@This(), dest: anytype) void {
        if (self.stopped) return;
        const t = self.writer.session.trace;
        t.put('f');
        const status: Status = if (t.fail == .flush) error.FlushFailed else {};
        _ = dest.push(status);
    }
});

fn report(t: *Trace, result: Status) void {
    result catch |err| t.put(switch (err) {
        error.WriteFailed => '!',
        error.FlushFailed => '?',
    });
}

const src = z.Op.spec(SourceSpec, .{});
const sink = z.pipe(.{ write, z.tap(report), z.terminate() });
const Writers = z.resource(Writer.start, Writer.stop);
const Sessions = z.resource(Session.start, Session.stop);
const TraceInput = z.input(*Trace);
const Base = app(.{ Writers, z.pipe(.{ src, sink }) });
const App = app(.{ app(.{ Base, Sessions }), TraceInput });

test "a dependency required by the original resource can arrive two extensions later" {
    var t: Trace = .{};
    try App.run(.{&t});
    try string("SW>ioioiofws", t.items());
    const Merged = app(.{ z.resources(.{ Writers, Sessions, TraceInput }), Base.plan.jobs[0].Stream });
    var other: Trace = .{};
    try Merged.run(.{&other});
    try string(t.items(), other.items());
}

test "an acquisition error rolls back earlier resources, skipping push and finish" {
    var t: Trace = .{ .fail = .acquire };
    try expectError(error.Unavailable, App.run(.{&t}));
    try string("SWs", t.items());
}

test "terminate stops the source at the first failed write" {
    var t: Trace = .{ .fail = .write };
    try App.run(.{&t});
    try string("SW>io!ws", t.items());
}

test "a final flush failure reaches report before resource release" {
    var t: Trace = .{ .fail = .flush };
    try App.run(.{&t});
    try string("SW>ioioiof?ws", t.items());
}

test "the final fold emission can report a write failure inside the pipeline" {
    const S = z.pipe(.{ src, z.fold(0, demo.plus), sink });
    const Totals = app(.{ Writers, TraceInput, Sessions, S });
    var t: Trace = .{ .fail = .write };
    try Totals.run(.{&t});
    try string("SW>iiio!ws", t.items());
}

test "void can be emitted more than once inside the pipe" {
    const Pulse = struct {
        fn make(In: type) type {
            return struct {
                pub const Output = void;
                pub fn push(_: *@This(), _: In, dest: anytype) z.Flow {
                    if (dest.push({}) == .done) return .done;
                    return dest.push({});
                }
            };
        }
    };
    const S = z.pipe(.{ z.Op.spec(Pulse.make, .{}), demo.fromRows(), z.fold(0, demo.plus), demo.save() });
    var out: demo.Report = .{};
    const Repeat = app(.{ z.resources(.{ z.input(demo.Rows), z.input(std.Io), z.input(*demo.Report) }), S });
    try Repeat.run(.{ std.testing.io, demo.Rows{ .items = &.{ 4, 5 } }, &out });
    try expect(18, out.total);
    try expect(1, out.flushes);
}

test "a concrete stream works without a pipe or an of factory" {
    const S = z.stream(struct {
        pub const Output = z.End;
        t: *Trace,
        pub fn push(self: *@This(), _: void, _: void) z.Flow {
            self.t.put('>');
            return .done;
        }
    });
    var t: Trace = .{};
    try app(.{ TraceInput, S }).run(.{&t});
    try string(">", t.items());
}

test "the inferred error set contains acquisition errors only" {
    var t: Trace = .{};
    const resultType = @TypeOf(App.run(.{&t}));
    const Actual = @typeInfo(resultType).error_union.error_set || error{};
    const Expected = error{Unavailable};
    try expect(Expected, Actual);
}

test "a fixed first input propagates through a nested pipe with no explicit of" {
    const entry = z.pipe(.{ demo.fromRows(), z.fold(0, demo.plus) });
    const chain = z.pipe(.{ entry, demo.save() });
    try expect(void, chain.input.?);
    var out: demo.Report = .{};
    const bindings: struct { std.Io, demo.Rows, *demo.Report } = .{ std.testing.io, demo.Rows{ .items = &.{ 4, 8 } }, &out };
    var live = chain.init(&bindings, {});
    _ = live.push({});
    live.finish();
    try expect(12, out.total);
    try expect(1, out.flushes);
}

test "app supplies void for a generic entry and a normal map gets its type upstream" {
    const pulse = struct {
        fn start(_: anytype) u32 {
            return 13;
        }
        fn inc(n: u32) u32 {
            return n + 1;
        }
    };
    const p = z.pipe(.{ z.map(pulse.start), z.map(pulse.inc), demo.save() });
    try std.testing.expect(p.input == null);
    const job = app(.{ z.input(*demo.Report), p });
    var out: demo.Report = .{};
    try job.run(.{&out});
    try expect(14, out.total);
}
