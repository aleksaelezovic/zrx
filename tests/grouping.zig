const std = @import("std");
const t = std.testing;
const z = @import("zrx");
const Database = struct { name: u8 };
const Log = struct { seen: [3]u8 = @splat(0) };

fn reader(comptime i: usize) type {
    return z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        db: *const Database,
        log: *Log,
        pub fn push(self: *Self, _: void, _: void) z.Flow {
            self.log.seen[i] = self.db.name;
            return .done;
        }
    });
}

const first = z.app(.{reader(0)});
const second = z.app(.{reader(1)});
const third = z.app(.{reader(2)});
const shared = z.value(Database{ .name = 'S' });
const local = z.value(Database{ .name = 'L' });
const runtime = z.resources(.{ z.input(std.Io), z.input(*Log), shared });

fn samePlan(A: type, B: type) bool {
    const a = A.plan;
    const b = B.plan;
    if (a.Resources != b.Resources or a.supervisor != b.supervisor or a.jobs.len != b.jobs.len) return false;
    for (a.jobs, b.jobs) |left, right| {
        if (left.Stream != right.Stream or left.scope != right.scope) return false;
    }
    return true;
}

test "plain nesting remains in the declaration and disappears from the plan" {
    const a = z.app(.{ first, second, third });
    const b = z.app(.{ z.app(.{ first, second }), third });
    const c = z.app(.{ first, z.app(.{ second, third }) });
    try t.expect(a != b and b != c);
    try t.expectEqual(3, a.declaration.len);
    try t.expectEqual(2, b.declaration.len);
    try t.expectEqual(2, b.declaration[0].app.len);
    try t.expect(comptime samePlan(a, b) and samePlan(b, c) and samePlan(z.app(.{a}), a));
    const full = z.app(.{ runtime, a });
    try t.expect(comptime samePlan(full, z.app(.{ runtime, reader(0), reader(1), reader(2) })));
    try t.expectEqual(1, full.plan.Resources.scope_count);
    try t.expectEqual(3, full.plan.jobs.len);
    var log: Log = .{};
    try full.run(.{ t.io, &log });
    try t.expectEqualStrings("SSS", &log.seen);
}

test "grouping complete apps is associative even when each owns local resources" {
    const a = z.app(.{ z.value(Database{ .name = 'A' }), first });
    const b = z.app(.{ z.value(Database{ .name = 'B' }), second });
    const c = z.app(.{ z.value(Database{ .name = 'C' }), third });
    const left = z.app(.{ z.app(.{ a, b }), c });
    const right = z.app(.{ a, z.app(.{ b, c }) });
    try t.expect(comptime samePlan(left, right) and samePlan(right, z.app(.{ a, b, c })));
    const full = z.app(.{ z.input(std.Io), z.input(*Log), left });
    try t.expectEqual(4, full.plan.Resources.scope_count);
    var log: Log = .{};
    try full.run(.{ &log, t.io });
    try t.expectEqualStrings("ABC", &log.seen);
}

test "changing the placement of a provider changes exactly the intended jobs" {
    const both = z.app(.{ runtime, z.app(.{ local, first, second }), third });
    const onlyFirst = z.app(.{ runtime, z.app(.{ local, first }), second, third });
    try t.expect(comptime !samePlan(both, onlyFirst));
    var log: Log = .{};
    try both.run(.{ &log, t.io });
    try t.expectEqualStrings("LLS", &log.seen);
    try onlyFirst.run(.{ &log, t.io });
    try t.expectEqualStrings("LSS", &log.seen);
}
