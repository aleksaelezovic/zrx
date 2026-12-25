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

test "three-way dispatch selects and delivers in one pass" {
    for (inputs) |items| {
        for ([_]u32{ 0, 1, 3, 0xffffffff }) |by| {
            try expectEqual(cases.threeWay(false, items, by), cases.threeWay(true, items, by));
        }
    }
}

test "bound handlers, predicates and source match runtime parameters used by hand" {
    const di = cases.di;
    for (inputs) |items| {
        for ([_]u32{ 0, 1, 2, 7, 0xffffffff }) |k| {
            for ([_]u32{ 0, 1, 8, 100, 0xffffffff }) |max| {
                const bias = @as(u64, max) *% k;
                try expectEqual(di.injected(false, items, k, max, bias), di.injected(true, items, k, max, bias));
                try expectEqual(di.dispatch(false, items, k, max), di.dispatch(true, items, k, max));
                try expectEqual(di.produced(false, items, k, bias), di.produced(true, items, k, bias));
                try expectEqual(di.branched(false, items, k, max, bias), di.branched(true, items, k, max, bias));
            }
        }
    }
}

test "resource acquisition, failure and cleanup match handwritten defer" {
    for (inputs) |items| {
        for ([_]u64{ 0, 7, 0xffffffffffffffff }) |seed| {
            for ([_]u32{ 0, 1, 7, 0xffffffff }) |k| {
                try expectEqual(cases.di.acquired(false, items, seed, k), cases.di.acquired(true, items, seed, k));
            }
        }
    }
}

test "custom receivers match direct loops through the first stop" {
    for (inputs) |items| {
        try expectEqual(cases.receiver(false, items), cases.receiver(true, items));
        try expectEqual(cases.receiverRoute(false, items), cases.receiverRoute(true, items));
        try expectEqual(cases.receiverLimit(false, items), cases.receiverLimit(true, items));
    }
}
