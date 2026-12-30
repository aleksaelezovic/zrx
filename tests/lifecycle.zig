const std = @import("std");
const z = @import("zrx");
const t = std.testing;

const Log = struct {
    const Self = @This();
    bytes: [16]u8 = undefined,
    len: usize = 0,
    started: [2]bool = .{ false, false },
    fail_at: ?u8 = null,
    fn append(self: *Self, ch: u8) void {
        self.bytes[self.len] = ch;
        self.len += 1;
    }
    fn entries(self: *const Self) []const u8 {
        return self.bytes[0..self.len];
    }
};

// These resources are intentionally independent. Even an unused resource
// in the parent must be acquired before the children.
fn tracked(comptime ch: u8) type {
    const P = struct {
        const Token = struct { name: u8 = ch };
        fn open(log: *Log) error{Unavailable}!Token {
            log.append(ch);
            if (log.fail_at == ch) return error.Unavailable;
            return .{};
        }
        fn close(log: *Log, _: Token) void {
            log.append(std.ascii.toLower(ch));
        }
    };
    return z.resource(P.open, P.close);
}

fn mark(comptime index: usize) type {
    return z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        log: *Log,
        pub fn push(self: *Self, _: void, _: void) z.Flow {
            self.log.started[index] = std.mem.eql(u8, "RAWN", self.log.entries());
            return .done;
        }
    });
}

const api = z.app(.{ mark(0), tracked('A') });
const nested = z.app(.{ tracked('N'), mark(1) });
const worker = z.app(.{ nested, tracked('W') });
const group = z.app(.{ api, worker, tracked('R'), z.input(*Log), z.input(std.Io) });

test "root before children, nested acquisitions before execution, exact reverse on release" {
    var log: Log = .{};
    try group.run(.{ &log, t.io });
    try t.expectEqualStrings("RAWNnwar", log.entries());
    try t.expectEqual([2]bool{ true, true }, log.started);
}

test "a failed grandchild releases earlier sibling and ancestors without starting pipelines" {
    var log: Log = .{ .fail_at = 'N' };
    try t.expectError(error.Unavailable, group.run(.{ &log, t.io }));
    try t.expectEqualStrings("RAWNwar", log.entries());
    try t.expectEqual([2]bool{ false, false }, log.started);
}

test "a child borrows its parent's exact instance and releases it only once" {
    const Parent = struct {
        const Self = @This();
        n: usize = 0,
        fn open() Self {
            return .{};
        }
        fn close(answer: *usize, self: *Self) void {
            answer.* += self.n;
        }
    };
    const Child = struct {
        const Self = @This();
        p: *Parent,
        fn open(p: *Parent) Self {
            p.n += 1;
            return .{ .p = p };
        }
        fn close(p: *Parent, self: *Self) void {
            if (p != self.p) @panic("copied parent");
            p.n += 10;
        }
    };
    const action = z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        p: *Parent,
        c: *Child,
        pub fn push(self: *Self, _: void, _: void) z.Flow {
            if (self.c.p != self.p) @panic("copied parent");
            self.p.n += 100;
            return .done;
        }
    });
    const child = z.app(.{ action, z.resource(Child.open, Child.close) });
    const root = z.app(.{ child, z.resource(Parent.open, Parent.close), z.input(*usize) });
    var answer: usize = 0;
    try root.run(.{&answer});
    try t.expectEqual(111, answer);
}

test "terminate is sticky after an error, including a late successful result" {
    const sink = z.terminate();
    var live = sink.of(error{Failed}!void).init(.{}, {});
    try t.expectEqual(z.Flow.more, live.push({}));
    try t.expectEqual(z.Flow.done, live.push(error.Failed));
    try t.expectEqual(z.Flow.done, live.push({}));
    live.finish();
    var bare = z.terminate().of(error{Failed}).init(.{}, {});
    try t.expectEqual(z.Flow.done, bare.push(error.Failed));
    bare.finish();
}
