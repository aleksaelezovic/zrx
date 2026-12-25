const std = @import("std");
const cases = @import("cases");
const expectEqual = std.testing.expectEqual;

const inputs = [_][]const u32{
    &.{},
    &.{7},
    &.{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13 },
    &.{ 0, 100, 3, 250, 9, 10, 4096, 2, 2, 2, 99, 1_000_000 },
    &.{ 0xffff_fffe, 0xffff_ffff },
};

test "map, filter, take and fold match their handwritten loops" {
    for (inputs) |items| {
        try expectEqual(cases.mapFilter(false, items), cases.mapFilter(true, items));
        try expectEqual(cases.flushed(false, items), cases.flushed(true, items));
        inline for (.{ 0, 1, 2, 5, 100 }) |n| {
            try expectEqual(cases.first(false, items, n), cases.first(true, items, n));
        }
    }
}

test "manual push and close match the handwritten loop" {
    for (inputs) |items| try expectEqual(cases.manual(false, items), cases.manual(true, items));
}

test "flatten on slices and arrays, including arrays produced by map" {
    const slices = [_][]const []const u32{ &.{}, &.{&.{}}, &inputs };
    for (slices) |rows| try expectEqual(cases.flattened(false, rows), cases.flattened(true, rows));
    const rows = [_][3]u32{ .{ 1, 3, 5 }, .{ 2, 4, 6 } };
    try expectEqual(cases.flattened(false, &rows), cases.flattened(true, &rows));
    for (inputs) |items| try expectEqual(cases.arrays(false, items), cases.arrays(true, items));
}

test "terminal branch matches two handwritten accumulators" {
    for (inputs) |items| try expectEqual(cases.branched(false, items), cases.branched(true, items));
}

test "rejoined items and tagged final values match their handwritten loops" {
    for (inputs) |items| {
        try expectEqual(cases.joined(false, items), cases.joined(true, items));
        try expectEqual(cases.tagged(false, items), cases.tagged(true, items));
    }
}

test "first match and rejoined folds match handwritten loops" {
    for (inputs) |items| {
        try expectEqual(cases.routed(false, items), cases.routed(true, items));
        try expectEqual(cases.routedFolds(false, items), cases.routedFolds(true, items));
    }
}
