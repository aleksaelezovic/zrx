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

test "filterMap and drain match optional values, errors and effects in loops" {
    for (inputs) |items| {
        try expectEqual(cases.mappedValues(false, items), cases.mappedValues(true, items));
        try expectEqual(cases.mappedErrors(false, items), cases.mappedErrors(true, items));
        try expectEqual(cases.di.drained(false, items, 13), cases.di.drained(true, items, 13));
    }
}

test "filterMap stops after three accepted digits" {
    const text = [_]u32{ '/', '0', 'x', '9', ':', '3', '7' };
    for (0..text.len + 1) |len| {
        try expectEqual(cases.firstDigits(false, text[0..len]), cases.firstDigits(true, text[0..len]));
    }
    try expectEqual(12, cases.firstDigits(true, &text));
}

test "skip counts filtered items and takeWhile stops at the first rejection" {
    for (inputs) |items| {
        inline for (.{ 0, 1, 3, 5, 100 }) |n| {
            try expectEqual(cases.skipped(false, items, n), cases.skipped(true, items, n));
            try expectEqual(cases.prefix(false, items, n), cases.prefix(true, items, n));
        }
        for ([_]u32{ 0, 1, 7, 101, 0xffffffff }) |max| {
            try expectEqual(cases.di.takenWhile(false, items, max), cases.di.takenWhile(true, items, max));
            try expectEqual(cases.di.skippedWhile(false, items, max), cases.di.skippedWhile(true, items, max));
        }
    }
}

test "scan delivers every update to a fold or a sink sharing state with tap" {
    for (inputs) |items| {
        try expectEqual(cases.scanned(false, items), cases.scanned(true, items));
        for ([_]u64{ 0, 7, 0xffffffffffffffff }) |seed| {
            try expectEqual(cases.di.running(false, items, seed), cases.di.running(true, items, seed));
        }
    }
}

test "concatenated sources match a single accumulator over successive loops" {
    for (inputs) |items| {
        try expectEqual(cases.iterated(false, items), cases.iterated(true, items));
        for ([_]u32{ 0, 1, 20 }) |end| {
            try expectEqual(cases.concatenated(false, items, end), cases.concatenated(true, items, end));
        }
    }
}

test "flatten on slices and arrays, including arrays produced by map" {
    const slices = [_][]const []const u32{ &.{}, &.{&.{}}, &inputs };
    for (slices) |rows| try expectEqual(cases.flattened(false, rows), cases.flattened(true, rows));
    const rows = [_][3]u32{ .{ 1, 3, 5 }, .{ 2, 4, 6 } };
    try expectEqual(cases.flattened(false, &rows), cases.flattened(true, &rows));
    for (inputs) |items| try expectEqual(cases.arrays(false, items), cases.arrays(true, items));
}

test "handler and source dependencies match runtime parameters used by hand" {
    const di = cases.di;
    for (inputs) |items| {
        for ([_]u32{ 0, 1, 2, 7, 0xffffffff }) |k| {
            for ([_]u32{ 0, 1, 8, 100, 0xffffffff }) |max| {
                const bias = @as(u64, max) *% k;
                try expectEqual(di.injected(false, items, k, max, bias), di.injected(true, items, k, max, bias));
                try expectEqual(di.produced(false, items, k, bias), di.produced(true, items, k, bias));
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

test "provided and per-item resources match handwritten cleanup" {
    const di = cases.di;
    for (inputs) |items| {
        for ([_]u64{ 0, 7, 0xffffffffffffffff }) |seed| {
            for ([_]u32{ 0, 1, 7, 0xffffffff }) |k| {
                try expectEqual(di.provided(false, items, seed, k), di.provided(true, items, seed, k));
                try expectEqual(di.perItem(false, items, seed, k), di.perItem(true, items, seed, k));
            }
        }
    }
}

test "manual streams borrow a resource through its release" {
    for (inputs) |items| try expectEqual(cases.di.borrowed(false, items), cases.di.borrowed(true, items));
}
