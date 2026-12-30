const std = @import("std");
const z = @import("zrx");
const t = std.testing;

fn Key(comptime index: usize) type {
    return struct {
        pub const id = index;
        value: usize,
    };
}

fn All(comptime n: usize) type {
    var keys: [n]type = undefined;
    for (&keys, 0..) |*T, i| T.* = *const Key(i);
    return @Tuple(&keys);
}

fn deep(comptime n: usize) type {
    const S = z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        sum: *usize,
        keys: All(n),
        pub fn push(self: *Self, _: void, _: void) z.Flow {
            inline for (self.keys, 0..) |key, i| {
                if (key.value != i + 1) @panic("wrong dependency");
                self.sum.* += key.value;
            }
            return .done;
        }
    });
    var A = z.app(.{ z.value(Key(0){ .value = 1 }), S });
    for (1..n) |i| A = z.app(.{ z.value(Key(i){ .value = i + 1 }), A });
    return z.app(.{ z.input(*usize), A });
}

test "64 distinct types, all read from a single pipeline" {
    const A = deep(64);
    try t.expectEqual(65, A.plan.Resources.scope_count);
    try t.expectEqual(@sizeOf(usize), @sizeOf(A.plan.Resources.Deps));
    var sum: usize = 0;
    try A.run(.{&sum});
    try t.expectEqual(2080, sum);
}

test "a local constant hides a mutable parent through two more scopes" {
    const Reader = z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        number: *const Key(0),
        sum: *usize,
        pub fn push(self: *Self, _: void, _: void) z.Flow {
            self.sum.* = self.number.value;
            return .done;
        }
    });
    const leaf = z.app(.{ Reader, z.value(Key(2){ .value = 2 }) });
    const mid = z.app(.{ z.value(Key(1){ .value = 1 }), leaf });
    const nearest = z.app(.{ z.value(Key(0){ .value = 9 }), mid });
    const A = z.app(.{ z.input(*Key(0)), z.input(*usize), nearest });
    var original: Key(0) = .{ .value = 44 };
    var result: usize = 0;
    try A.run(.{ &original, &result });
    try t.expectEqual(9, result);
    try t.expectEqual(44, original.value);
}

test "specialize a long generic pipe once the input is known" {
    const Steps = struct {
        fn inc(x: anytype) @TypeOf(x) {
            return x + 1;
        }
    };
    const finish = z.stream(struct {
        const Self = @This();
        pub const Output = z.End;
        result: *u32,
        pub fn push(self: *Self, value: u32, _: void) z.Flow {
            self.result.* = value;
            return .done;
        }
    });
    const chain = comptime blk: {
        var steps: [65]type = @splat(z.map(Steps.inc));
        steps[64] = finish;
        break :blk z.pipe(steps);
    };
    try t.expect(chain.of(u32).Output == z.End);
    try t.expectEqual(65, chain.params.children.len);
    var result: u32 = 0;
    chain.once(.{&result}, @as(u32, 1));
    try t.expectEqual(65, result);
}
