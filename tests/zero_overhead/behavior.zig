//! Both variants of every zero-overhead fixture must compute the same
//! thing; otherwise comparing their code would mean nothing.
const std = @import("std");
const cases = @import("cases");

const inputs = [_][]const u32{
    &.{},
    &.{7},
    &.{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13 },
    &.{ 0, 100, 3, 250, 9, 10, 4096, 2, 2, 2, 99, 1_000_000 },
};

fn expectSame(comptime case: anytype, args: anytype) !void {
    var with: u64 = 99;
    var without: u64 = 99;
    @call(.auto, case, .{true} ++ args ++ .{&with});
    @call(.auto, case, .{false} ++ args ++ .{&without});
    try std.testing.expectEqual(without, with);
}

test "sumScaled, nested" {
    for (inputs) |items| for ([_]u32{ 0, 1, 3 }) |by| {
        try expectSame(cases.sumScaled, .{ items, by });
        try expectSame(cases.nested, .{ items, by });
    };
}

test "seeded and annotated" {
    for (inputs) |items| for ([_]u64{ 0, 5, std.math.maxInt(u64) }) |seed| {
        try expectSame(cases.seeded, .{ items, seed });
        try expectSame(cases.annotated, .{ items, seed });
    };
}

test "running" {
    for (inputs) |items| {
        var with: [2]u64 = .{ 3, 4 };
        var without: [2]u64 = .{ 3, 4 };
        cases.running(true, items, &with[0], &with[1]);
        cases.running(false, items, &without[0], &without[1]);
        try std.testing.expectEqual(without, with);
    }
}

test "routed, routedTake, wideRoute, branched, branchedFolds" {
    for (inputs) |items| inline for (.{ cases.routed, cases.routedTake, cases.wideRoute, cases.branched, cases.branchedFolds }) |case| {
        try expectSame(case, .{items});
    };
}

test "firstLarge, afterSmall" {
    for (inputs) |items| inline for (.{ 0, 1, 2, 5, 100 }) |n| {
        inline for (.{ cases.firstLarge, cases.afterSmall }) |case| {
            var with: u64 = 99;
            var without: u64 = 99;
            case(true, items, n, &with);
            case(false, items, n, &without);
            try std.testing.expectEqual(without, with);
        }
    };
}

test "flattened" {
    const rows = [_][]const []const u32{ &.{}, &.{&.{}}, &inputs };
    for (rows) |row| try expectSame(cases.flattened, .{row});
}

test "a step emitting arrays by value" {
    for (inputs) |items| try expectSame(cases.stepArrays, .{items});
    try expectSame(cases.stepArrays, .{@as([]const u32, &.{ 0xffff_fffe, 0xffff_ffff })});
}

test "sumChecked" {
    for (inputs) |items| {
        var with: u64 = 99;
        var without: u64 = 99;
        const a = cases.sumChecked(true, items, &with);
        const b = cases.sumChecked(false, items, &without);
        try std.testing.expectEqual(b, a);
        try std.testing.expectEqual(without, with);
    }
}

test "custom pipe with runtime state and a final step" {
    for (inputs) |items| for ([_]u32{ 0, 13, std.math.maxInt(u32) }) |seed| {
        try expectSame(cases.custom, .{ items, seed });
    };
}

test "sumRecovered" {
    for (inputs) |items| try expectSame(cases.sumRecovered, .{items});
}
