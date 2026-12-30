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
    p.runOne(.{&report}, @as(u32, 42));
    try t.expectEqual(85, report.total);
    p.runOne(.{&report}, @as(u32, 1));
    try t.expectEqual(3, report.total);
    try t.expectEqual(2, report.flushes);
    demo.save().runOne(.{&report}, @as(u32, 7));
    try t.expectEqual(7, report.total);
    p.runOne(.{&report}, @as(u32, 3));
    try t.expectEqual(7, report.total);
    try t.expectEqual(4, report.writes);
}
test "one input to flatten can yield several values or none" {
    const p = z.pipe(.{ z.flatten(), z.fold(0, demo.plus), demo.save() });
    var report: demo.Report = .{};
    const values = [_]u32{ 2, 3, 4 };
    p.runOne(.{&report}, values);
    try t.expectEqual(9, report.total);
    p.runOne(.{&report}, @as([]const u32, &.{}));
    try t.expectEqual(0, report.total);
    try t.expectEqual(2, report.flushes);
}

test "one input ending early still finishes the chain once" {
    const early = z.stream(struct {
        pub const Output = z.End;
        report: *demo.Report,
        pub fn push(self: *@This(), n: u32, _: void) z.Flow {
            self.report.total += n;
            return .done;
        }
        pub fn flush(self: *@This(), _: void) void {
            self.report.flushes += 1;
        }
    });
    var report: demo.Report = .{};
    z.pipe(.{ z.flatten(), early }).runOne(.{&report}, [_]u32{ 7, 9 });
    try t.expectEqual(7, report.total);
    try t.expectEqual(1, report.flushes);
}

test "explicit init gives push its literal type" {
    const p = z.pipe(.{ z.map(twice), demo.save() });
    var report: demo.Report = .{};
    var instance = p.init(u32, .{&report}, {});
    _ = instance.push(42);
    instance.finish();
    try t.expectEqual(84, report.total);
    try t.expectEqual(1, report.flushes);
}
