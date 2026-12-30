const std = @import("std");
const z = @import("zrx");
const ex = @import("service_fixture.zig");
const t = std.testing;

test "provider order and app order do not affect lexical lookup" {
    const other = z.app(.{ ex.api, ex.worker, ex.runtime });
    const nested = z.app(.{z.app(.{ ex.api, ex.runtime, z.app(.{ex.worker}) })});
    inline for (.{ ex.service, other, nested }) |Service| {
        var report: ex.Report = .{};
        try Service.run(.{ &report, t.io });
        try t.expectEqualStrings("shared", report.api_name);
        try t.expectEqualStrings("private", report.worker_name);
        try t.expectEqualStrings("shared", report.db_name);
        try t.expectEqualStrings("private", report.queue_name);
        try t.expectEqualStrings("shared", report.db_released_with);
        try t.expectEqualStrings("private", report.queue_released_with);
        try t.expect(!report.db_active and !report.queue_active);
    }
}

test "a failed child acquisition releases the parent before any pipeline starts" {
    var report: ex.Report = .{ .fail_queue = true };
    try t.expectError(error.QueueUnavailable, ex.service.run(.{ t.io, &report }));
    try t.expectEqualStrings("", report.api_name);
    try t.expectEqualStrings("", report.worker_name);
    try t.expectEqualStrings("", report.queue_released_with);
    try t.expectEqualStrings("shared", report.db_released_with);
    try t.expect(!report.db_active and !report.queue_active);
}

test "concurrent error set includes acquisition, cancellation, and task launch" {
    var report: ex.Report = .{};
    const E = @typeInfo(@TypeOf(ex.service.run(.{ t.io, &report }))).error_union.error_set || error{};
    try t.expectEqual(error{ QueueUnavailable, Canceled, ConcurrencyUnavailable }, E);
}

const Local = struct {
    n: usize = 0,
    finished: usize = 0,
    fn acquire() Local {
        return .{};
    }
};
const count = z.stream(struct {
    const Self = @This();
    pub const Output = z.End;
    state: *Local,
    pub fn push(self: *Self, _: void, _: void) z.Flow {
        self.state.n += 1;
        return .done;
    }
    pub fn finish(self: *Self, _: void) void {
        self.state.finished += 1;
        if (self.state.n != 1) @panic("expected a new resource instance");
    }
});

test "two occurrences of one app get two instances of their local resource" {
    const child = z.app(.{ z.resource(Local.acquire, null), count });
    const both = z.app(.{ child, z.input(std.Io), child });
    try both.run(.{t.io});
}

const Incoming = error{BadRow}!u8;
fn invalid(_: void) Incoming {
    return error.BadRow;
}
const receive = z.stream(struct {
    const Self = @This();
    pub const Output = z.End;
    seen: *bool,
    pub fn push(self: *Self, item: Incoming, _: void) z.Flow {
        _ = item catch |err| {
            self.seen.* = err == error.BadRow;
            return .done;
        };
        return .more;
    }
});

test "an item error is data for the next operator and is absent from run's error set" {
    const p = z.pipe(.{ z.map(invalid), receive });
    const single = z.app(.{ z.input(*bool), p });
    var seen = false;
    const E = @typeInfo(@TypeOf(single.run(.{&seen}))).error_union.error_set || error{};
    try t.expectEqual(error{}, E);
    try single.run(.{&seen});
    try t.expect(seen);
    seen = false;
    p.run(.{&seen});
    try t.expect(seen);
    seen = false;
    p.run(.{&seen});
    try t.expect(seen);
}

test "direct stream run returns void and finishes after done" {
    var state: Local = .{};
    try t.expectEqual(void, @TypeOf(count.run(.{&state})));
    count.run(.{&state});
    try t.expectEqual(1, state.n);
    try t.expectEqual(1, state.finished);
}

test "a read-only child binding wins over a mutable pointer in its parent" {
    const check = z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        observed: *const Local,
        pub fn push(self: *Self, _: void, _: void) z.Flow {
            std.debug.assert(self.observed.n == 99);
            return .done;
        }
        pub fn finish(self: *Self, _: void) void {
            if (self.observed.n != 99) @panic("wrong slot");
        }
    });
    const child = z.app(.{ z.value(Local{ .n = 99 }), check });
    const outer = z.app(.{ child, z.input(*Local) });
    var parent: Local = .{};
    try outer.run(.{&parent});
    try t.expectEqual(0, parent.n);
}

test "an ordinary aggregate is still constructed recursively from visible providers" {
    const Options = struct { config: ex.Config, retries: usize = 5 };
    const nested = z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        opts: Options,
        ok: *bool,
        pub fn push(self: *Self, _: void, _: void) z.Flow {
            self.ok.* = std.mem.eql(u8, self.opts.config.name, "nested") and self.opts.retries == 5;
            return .done;
        }
    });
    const child = z.app(.{ nested, z.value(ex.Config{ .name = "nested" }) });
    const parent = z.app(.{ child, z.input(*bool), z.value(ex.Config{ .name = "parent" }) });
    var ok = false;
    try parent.run(.{&ok});
    try t.expect(ok);
}

test "an infallible sink can consume a failed write as an item, leaving only acquisition errors" {
    const Example = struct {
        const Status = error{WriteFailed}!void;
        const Target = struct {};
        fn open() error{OpenFailed}!Target {
            return .{};
        }
        fn write(_: *Target, _: void) Status {
            return error.WriteFailed;
        }
        const result = z.stream(struct {
            const Self = @This();
            pub const Output = z.End;
            handled: *bool,
            pub fn push(self: *Self, status: Status, _: void) z.Flow {
                status catch {
                    self.handled.* = true;
                };
                return .done;
            }
        });
    };
    const writer = z.resource(Example.open, null);
    const job = z.app(.{ writer, z.input(*bool), z.pipe(.{ z.map(Example.write), Example.result }) });
    var handled = false;
    const E = @typeInfo(@TypeOf(job.run(.{&handled}))).error_union.error_set || error{};
    try t.expectEqual(error{OpenFailed}, E);
    try job.run(.{&handled});
    try t.expect(handled);
}

test "declaration order breaks ties only between ready resources and release reverses acquisition" {
    const Trace = struct {
        const Self = @This();
        events: [4]u8 = undefined,
        len: usize = 0,
        fn add(self: *Self, ch: u8) void {
            self.events[self.len] = ch;
            self.len += 1;
        }
    };
    const provider = struct {
        fn make(comptime ch: u8) type {
            const P = struct {
                const Token = struct { tag: u8 = ch };
                fn open(log: *Trace) Token {
                    log.add(ch);
                    return .{};
                }
                fn close(log: *Trace, _: Token) void {
                    log.add(std.ascii.toLower(ch));
                }
            };
            return z.resource(P.open, P.close);
        }
    }.make;
    const done = z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        pub fn push(_: *Self, _: void, _: void) z.Flow {
            return .done;
        }
    });
    const a = provider('A');
    const b = provider('B');
    var trace: Trace = .{};
    try z.app(.{ a, b, done, z.input(*Trace) }).run(.{&trace});
    try t.expectEqualStrings("ABba", &trace.events);
    trace = .{};
    try z.app(.{ b, done, a, z.input(*Trace) }).run(.{&trace});
    try t.expectEqualStrings("BAab", &trace.events);
}

test "the worker borrows the same database and shadows just the configuration" {
    const io = t.io;
    var report: ex.Report = .{};
    const plan = ex.service.plan;
    var owner: plan.Resources = .{};
    {
        const root = try owner.acquire(.{ io, &report });
        defer owner.release();
        const worker = owner.view(1);

        // These checks inspect the dependency views used by the actual jobs.
        try t.expectEqual(1, plan.jobs[0].scope);
        try t.expectEqual(0, plan.jobs[1].scope);
        try t.expectEqual(@sizeOf(usize), @sizeOf(@TypeOf(worker)));
        try t.expect(z.inject(*const std.Io, root) == z.inject(*const std.Io, worker));
        try t.expect(z.inject(*ex.Report, root) == z.inject(*ex.Report, worker));
        const r = z.inject(*const ex.Config, root);
        const w = z.inject(*const ex.Config, worker);
        try t.expect(r != w);
        try t.expectEqualStrings("shared", r.name);
        try t.expectEqualStrings("private", w.name);
        try t.expect(z.inject(*const ex.Database, worker) == z.inject(*const ex.Database, root));
        try t.expectEqualStrings("shared", z.inject(*const ex.Database, worker).name);
        try t.expectEqualStrings("private", z.inject(*const ex.Queue, worker).name);
    }
    try t.expectEqualStrings("shared", report.db_released_with);
    try t.expectEqualStrings("private", report.queue_released_with);
}

const App = z.App;
const ApiStream = ex.api_pipeline;
const WorkerStream = ex.worker_pipeline;

// This is the declaration in service_fixture.zig expanded by hand.
const expected: App = &.{
    .{ .app = &.{
        .{ .resource = ex.queue },
        .{ .resource = ex.worker_config },
        .{ .stream = WorkerStream },
    } },
    .{ .resource = ex.runtime },
    .{ .app = &.{
        .{ .stream = ApiStream },
    } },
};

fn checkTree(comptime actual: App, comptime wanted: App) void {
    std.debug.assert(actual.len == wanted.len);
    for (actual, wanted) |a, w| switch (w) {
        .app => |sub| checkTree(a.app, sub),
        .resource => |R| std.debug.assert(a.resource == R),
        .stream => |S| std.debug.assert(a.stream == S),
    };
}

test "declarations retain nesting while jobs only need a scope index" {
    comptime {
        checkTree(ex.service.declaration, expected);
        const plan = ex.service.plan;
        std.debug.assert(plan.Resources.scope_count == 2);
        std.debug.assert(plan.jobs.len == 2);
        std.debug.assert(plan.jobs[0].Stream == WorkerStream and plan.jobs[0].scope == 1);
        std.debug.assert(plan.jobs[1].Stream == ApiStream and plan.jobs[1].scope == 0);
    }
}
