const std = @import("std");
const cases = @import("cases");
const expect = std.testing.expectEqual;

test "each exported pipeline agrees with its loop on empty, short and overflowing inputs" {
    const inputs = [_][]const u32{
        &.{},
        &.{7},
        &.{ 2, 4, 6 },
        &.{ 1, 3, 4, 0, 11 },
        &.{ 0, 42, 7 },
        &.{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13 },
        &.{ 0xffffffff, 0x80000000, 7, 0, 0xffffffff },
    };
    for (inputs) |items| {
        for ([_]u32{ 0, 1, 3, 0xFFFFFFFF }) |by| {
            try expect(cases.sumScaled(false, items, by), cases.sumScaled(true, items, by));
        }
        try expect(cases.scoped(false, items), cases.scoped(true, items));
        try expect(cases.untilZero(false, items), cases.untilZero(true, items));
        try expect(cases.lastOdd(false, items), cases.lastOdd(true, items));
    }
}
