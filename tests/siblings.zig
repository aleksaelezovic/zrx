//! Checks for the single resource shared by all jobs.
const std = @import("std");
const t = std.testing;
const z = @import("zrx");
const Config = struct { id: usize };
const Log = struct {
    fail_at: ?usize = null,
    bytes: [32]u8 = undefined,
    n: usize = 0,
    results: [2]usize = .{ 0, 0 },
    fn note(self: *Log, c: u8, id: usize) void {
        self.bytes[self.n] = c + @as(u8, @intCast(id));
        self.n += 1;
    }
    fn chars(self: *Log) []const u8 {
        return self.bytes[0..self.n];
    }
};
const Root = struct {
    fn open(log: *Log) Root {
        log.note('R', 0);
        return .{};
    }
    fn close(log: *Log, _: Root) void {
        log.note('r', 0);
    }
};
const Session = struct {
    id: usize,
    fn open(log: *Log, c: Config) Session {
        log.note('A', c.id);
        return .{ .id = c.id };
    }
    fn close(log: *Log, c: Config, item: *Session) void {
        if (c.id != item.id) @panic("release sees wrong parent");
        log.note('a', c.id);
    }
};
const Channel = struct {
    session: *Session,
    fn open(log: *Log, s: *Session) error{Failed}!Channel {
        log.note('M', s.id);
        if (log.fail_at == s.id) return error.Failed;
        return .{ .session = s };
    }
    fn close(log: *Log, s: *Session, item: *Channel) void {
        if (s != item.session) @panic("release sees wrong instance");
        log.note('m', s.id);
    }
};
const mark = z.stream(struct {
    const Self = @This();
    pub const Output = z.End;
    channel: *Channel,
    inherited: *const Config,
    log: *Log,
    pub fn push(self: *Self, _: void, _: void) z.Flow {
        const i = self.inherited.id;
        if (self.channel.session.id != i) @panic("incorrect sibling");
        self.log.results[i] = 100 + i;
        return .done;
    }
});
const runtime = z.resources(.{ z.input(*Log), z.input(std.Io), z.resource(Root.open, Root.close) });
const channel = z.resource(Channel.open, Channel.close);
const session = z.resource(Session.open, Session.close);
const nested = z.resources(.{ channel, session }); // unordered within this scope
const leaf = z.app(.{ mark, nested });
const left = z.app(.{ leaf, z.value(Config{ .id = 0 }) });
const right = z.app(.{ z.value(Config{ .id = 1 }), leaf });
const service = z.app(.{ left, runtime, right });

test "two grandchild occurrences see their respective parent and release in reverse" {
    var log: Log = .{};
    try service.run(.{ t.io, &log });
    try t.expectEqualStrings("RAMBNnbmar", log.chars());
    try t.expectEqual([2]usize{ 100, 101 }, log.results);
}
test "rollback includes the acquired prefix of the failing grandchild" {
    var log: Log = .{ .fail_at = 1 };
    try t.expectError(error.Failed, service.run(.{ t.io, &log }));
    try t.expectEqualStrings("RAMBNbmar", log.chars());
    try t.expectEqual([2]usize{ 0, 0 }, log.results);
}
test "a composite resource works without an app and its child can borrow from its parent" {
    const RootGroup = z.resources(.{ runtime, z.value(Config{ .id = 0 }) });
    const Both = z.app(.{ RootGroup, leaf }).plan.Resources;
    var log: Log = .{};
    {
        var owner: Both = .{};
        const deps = try owner.acquire(.{ &log, t.io });
        defer owner.release();
        const outer = z.inject(*const Config, deps);
        const inner = z.inject(*const Config, owner.view(1));
        try t.expect(outer == inner);
        try t.expect(z.inject(*Channel, owner.view(1)).session == z.inject(*Session, owner.view(1)));
        try t.expectEqualStrings("RAM", log.chars());
    }
    try t.expectEqualStrings("RAMmar", log.chars());
}
test "a complete stream can emit void before its actual terminal" {
    const noop = z.stream(struct {
        const Self = @This();
        pub const Output = void;
        pub fn push(_: *Self, _: void, dest: anytype) z.Flow {
            return dest.push({});
        }
    });
    const consume = z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        count: *usize,
        pub fn push(self: *Self, _: void, _: void) z.Flow {
            self.count.* += 1;
            return .done;
        }
    });
    var n: usize = 0;
    const p = z.pipe(.{ noop, consume });
    p.run(.{&n});
    p.run(.{&n});
    try t.expectEqual(2, n);
}
