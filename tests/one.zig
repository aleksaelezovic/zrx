const std = @import("std");
const z = @import("zrx");
const demo = @import("rows_fixture.zig");
const t = std.testing;

fn twice(n: u32) u32 {
    return 2 * n;
}

test "typed items supply the input and each call gets fresh state" {
    const p = z.pipe(.{ z.map(twice), z.fold(1, demo.plus), demo.save() });
    var report: demo.Report = .{};
    p.once(.{&report}, @as(u32, 42));
    try t.expectEqual(85, report.total);
    p.once(.{&report}, @as(u32, 1));
    try t.expectEqual(3, report.total);
    try t.expectEqual(2, report.finishes);
    demo.save().once(.{&report}, @as(u32, 7));
    try t.expectEqual(7, report.total);
    p.once(.{&report}, @as(u32, 3));
    try t.expectEqual(7, report.total);
    try t.expectEqual(4, report.writes);
}

test "one input to flatten can yield several values or none" {
    const p = z.pipe(.{ z.flatten(), z.fold(0, demo.plus), demo.save() });
    var report: demo.Report = .{};
    const values = [_]u32{ 2, 3, 4 };
    p.once(.{&report}, values);
    try t.expectEqual(9, report.total);
    p.once(.{&report}, @as([]const u32, &.{}));
    try t.expectEqual(0, report.total);
    try t.expectEqual(2, report.finishes);
}

test "one input ending early still finishes the chain once" {
    const early = z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        report: *demo.Report,
        pub fn push(self: *Self, n: u32, _: void) z.Flow {
            self.report.total += n;
            return .done;
        }
        pub fn finish(self: *Self, _: void) void {
            self.report.finishes += 1;
        }
    });
    var report: demo.Report = .{};
    z.pipe(.{ z.flatten(), early }).once(.{&report}, [_]u32{ 7, 9 });
    try t.expectEqual(7, report.total);
    try t.expectEqual(1, report.finishes);
}

test "explicit init gives push its literal type" {
    const p = z.pipe(.{ z.map(twice), demo.save() });
    var report: demo.Report = .{};
    var instance = p.of(u32).init(.{&report}, {});
    _ = instance.push(42);
    instance.finish();
    try t.expectEqual(84, report.total);
    try t.expectEqual(1, report.finishes);
}

test "once accepts either the inferred item type or a specialized literal" {
    const double = z.map(twice);
    try t.expectEqual(?u32, double.of(u32).Result);
    try t.expectEqual(@as(?u32, 42), double.once(.{}, @as(u32, 21)));
    try t.expectEqual(@as(?u32, 42), double.of(u32).once(.{}, 21));
    try t.expectEqual(void, demo.save().of(u32).Result);
    var report: demo.Report = .{};
    demo.save().of(u32).once(.{&report}, 7);
    try t.expectEqual(7, report.total);
}

test "once stops at the first accepted value and returns null for no output" {
    const Count = struct {
        fn even(visits: *usize, n: u32) bool {
            visits.* += 1;
            return n % 2 == 0;
        }
    };
    const find = z.pipe(.{ z.flatten(), z.filter(Count.even) });
    var visits: usize = 0;
    try t.expectEqual(@as(?u32, 8), find.once(.{&visits}, [_]u32{ 3, 5, 8, 10 }));
    try t.expectEqual(3, visits);
    try t.expectEqual(@as(?u32, null), find.once(.{&visits}, [_]u32{ 3, 5 }));
    try t.expectEqual(5, visits);
}

test "once captures the first value even when it arrives at finish" {
    const total = z.pipe(.{ z.flatten(), z.fold(1, demo.plus), z.map(twice) });
    try t.expectEqual(@as(?u32, 14), total.once(.{}, [_]u32{ 1, 2, 3 }));
    try t.expectEqual(@as(?u32, 2), total.once(.{}, @as([]const u32, &.{})));
}

test "finish after done cannot replace the first output" {
    const emit = z.stream(struct {
        const Self = @This();
        pub const Output = u32;
        calls: *u32,

        pub fn push(_: *Self, n: u32, dest: anytype) z.Flow {
            return dest.push(n);
        }

        pub fn finish(self: *Self, dest: anytype) void {
            self.calls.* += 1;
            if (dest.push(42) != .done) @panic("first destination reopened");
        }
    });
    var calls: u32 = 0;
    try t.expectEqual(@as(?u32, 5), emit.once(.{&calls}, @as(u32, 5)));
    try t.expectEqual(1, calls);
}

test "void, null and error items are distinct from an empty result" {
    const events = z.flatten().of([]const void);
    try t.expect(events.once(.{}, &.{{}}) != null);
    try t.expect(events.once(.{}, &.{}) == null);
    const item = z.flatten().once(.{}, [_]?u32{ null, 1 });
    try t.expect(item != null and item.? == null);
    const E = error{Failed}!u32;
    const result = z.flatten().once(.{}, [_]E{ error.Failed, 1 });
    try t.expectError(error.Failed, result.?);
}
