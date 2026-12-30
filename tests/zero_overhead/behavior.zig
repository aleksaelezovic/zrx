const std = @import("std");
const core = @import("cases");
const cases = core.loops;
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

test "manual push and finish match the handwritten loop" {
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

test "flatMap borrows each payload and skips empty ones" {
    try expectEqual(cases.payloads(false, &inputs), cases.payloads(true, &inputs));
}

test "flatten reads only initialized batch elements" {
    const groups = [_]cases.Group{
        .{ .items = undefined, .len = 0 },
        .{ .items = .{ 2, 7, undefined, undefined }, .len = 2 },
        .{ .items = .{ 3, 5, 8, 13 }, .len = 4 },
        .{ .items = .{ 1, undefined, undefined, undefined }, .len = 1 },
    };
    for (0..groups.len + 1) |len| {
        try expectEqual(cases.batchItems(false, groups[0..len]), cases.batchItems(true, groups[0..len]));
    }
}

test "mixed emissions match a loop through row boundaries and both stop signals" {
    const choices = [_][]const u32{ &.{}, &.{2}, &.{ 3, 5 }, &.{ 7, 11, 13, 17 }, &.{0xffff_fffe}, &.{0xffff_ffff} };
    // Enumerate short streams including repeated skips and stops inside a row.
    var rows: [4][]const u32 = undefined;
    var combinations: usize = 1;
    for (0..rows.len + 1) |len| {
        for (0..combinations) |index| {
            var i = index;
            for (rows[0..len]) |*row| {
                row.* = choices[i % choices.len];
                i /= choices.len;
            }
            inline for (.{ null, 0, 1, 2, 5, 10 }) |limit| {
                const expected = cases.expanded(false, rows[0..len], limit);
                try expectEqual(expected, cases.expanded(true, rows[0..len], limit));
            }
        }
        combinations *= choices.len;
    }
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

test "full and partial batch weights match a handwritten buffer" {
    for (inputs) |items| {
        for (0..items.len + 1) |len| {
            const prefix = items[0..len];
            try expectEqual(cases.batchPrefix(false, prefix), cases.batchPrefix(true, prefix));
            inline for (.{ 2, 3, 4, 5, 8, 9, 64 }) |n| {
                try expectEqual(cases.batched(false, prefix, n), cases.batched(true, prefix, n));
            }
        }
    }
}

test "large generated rows match in-place production through early stop" {
    for (inputs) |items| {
        inline for (.{ false, true }) |stop| {
            try expectEqual(cases.largeRows(false, items, stop), cases.largeRows(true, items, stop));
        }
    }
}

test "fold consumes mapped rows by value" {
    for (inputs) |items| {
        const expected = cases.wideRows(false, items, false);
        try expectEqual(expected, cases.wideRows(true, items, false));
        try expectEqual(expected, cases.wideRows(false, items, true));
        try expectEqual(expected, cases.wideRows(true, items, true));
    }
}

test "incremental generation stops after the first five values" {
    for (inputs) |items| {
        const actual = cases.generated(true, items);
        try expectEqual(cases.generated(false, items), actual);
        try expectEqual(cases.largeRows(false, items, true), actual);
    }
}

test "each exported pipeline agrees with its loop on empty, short and overflowing inputs" {
    const values = [_][]const u32{
        &.{},
        &.{7},
        &.{ 2, 4, 6 },
        &.{ 1, 3, 4, 0, 11 },
        &.{ 0, 42, 7 },
        &.{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13 },
        &.{ 0xffffffff, 0x80000000, 7, 0, 0xffffffff },
    };
    for (values) |items| {
        for ([_]u32{ 0, 1, 3, 0xFFFFFFFF }) |by| {
            try expectEqual(core.sumScaled(false, items, by), core.sumScaled(true, items, by));
        }
        try expectEqual(core.scoped(false, items), core.scoped(true, items));
        try expectEqual(core.untilZero(false, items), core.untilZero(true, items));
        try expectEqual(core.lastOdd(false, items), core.lastOdd(true, items));
    }
}

test "once matches loops for early stop and final emission" {
    for (inputs) |items| {
        try expectEqual(core.firstOdd(false, items), core.firstOdd(true, items));
        try expectEqual(core.capturedSum(false, items), core.capturedSum(true, items));
    }
}
